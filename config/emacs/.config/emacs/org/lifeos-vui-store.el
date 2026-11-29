;; -*- lexical-binding: t -*-
;;; org/lifeos-vui-store.el --- Reactive data store, schemas, query & write-back for LifeOS VUI

;;; Commentary:
;; Headless, pure-Elisp data layer backing LifeOS Notion-style `vui.el' views.
;;
;; Authority invariants:
;; - Org files under `org-directory' remain authoritative for durable task,
;;   project, schedule, and delegation data.
;; - Saved view definitions (tabs, columns, filters, sorts, groupings) persist
;;   in a Git/Synctrain-synced `.eld' file (`my/lifeos-vui-views-file').
;; - All mutations write atomically back to Org via `supertag-service-org-*'
;;   when available, or directly via live Org markers, and emit debounced
;;   change notifications so mounted `vui.el' buffers reconcile immediately.

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'org-id)
(require 'seq)
(require 'subr-x)

(declare-function supertag-subscribe "supertag-core-store" (event-type callback))
(declare-function supertag-query-node-ids "supertag-query" (query-sexp))
(declare-function supertag-query-node-detail "supertag-query" (node-id))
(declare-function supertag-query-node-ids-by-tag "supertag-query" (tag-name &optional include-descendants))
(declare-function supertag-query-tags "supertag-query" ())
(declare-function supertag-node-get "supertag-node" (id))
(declare-function supertag-node-location-find "supertag-service-org" (node-id))
(declare-function supertag-service-org-set-property "supertag-service-org" (node-id property value))
(declare-function supertag-service-org-set-todo-state "supertag-service-org" (node-id state))
(declare-function supertag-service-org-create-node "supertag-service-org" (target-file title &optional tags content))
(declare-function my/lifeos-graph-analysis "lifeos-planning" ())
(declare-function my/lifeos-invalidate-project-analysis "lifeos-planning" (&rest _))
(declare-function my/lifeos-set-remaining-effort "lifeos-planning" (&optional minutes))
(declare-function my/lifeos-speckit-rows "lifeos-speckit" ())
(declare-function my/lifeos-speckit-feature-progress "lifeos-speckit" (spec-ref))
(declare-function my/lifeos-delegate-rows "lifeos-delegate" ())

(defvar supertag--initialized)
(defvar my/lifeos-project-analysis-cache)
(defvar my/lifeos-solver-last-good-result)
(defvar my/lifeos-analysis-updated-hook)

;;; Customization & hooks

(defcustom my/lifeos-vui-views-file nil
  "Path to the synced `.eld' file storing saved LifeOS table views.
When nil, defaults to `views.eld' inside `org-directory'."
  :type '(choice (const :tag "Default (org-directory/views.eld)" nil) file)
  :group 'my/lifeos)

(defcustom my/lifeos-vui-debounce-seconds 0.15
  "Debounce interval in seconds for coalescing reactive UI refresh events.
Set to 0 in headless tests for synchronous delivery."
  :type 'number
  :group 'my/lifeos)

(defcustom my/lifeos-vui-default-capture-file "inbox.org"
  "Relative filename under `org-directory' for zero-friction quick brain-dumps."
  :type 'string
  :group 'my/lifeos)

(defvar my/lifeos-vui-store-changed-hook nil
  "Normal hook run after local LifeOS VUI store mutations or saved-view updates.")

(defvar my/lifeos-vui-custom-providers nil
  "Alist mapping database symbols (e.g., `specs', `agents') to row-provider functions.")

;;; Column & Schema Registry

(defconst my/lifeos-vui-todo-order
  '("NEXT" "TODO" "WAITING" "SOMEDAY" "DONE" "CANCELLED")
  "Canonical sort order for Org TODO states.")

(defconst my/lifeos-vui-priority-order
  '("A" "B" "C" "D")
  "Canonical sort order for Org priorities.")

(defconst my/lifeos-vui-impact-order
  '("High" "Medium" "Low")
  "Canonical sort order for LifeOS IMPACT values.")

(defconst my/lifeos-vui-work-mode-choices
  '("Deep" "Shallow" "Errand" "Social")
  "Canonical LifeOS WORK_MODE values.")

(defconst my/lifeos-vui-confidence-choices
  '("High" "Medium" "Low")
  "Canonical ESTIMATE_CONFIDENCE values.")

(defconst my/lifeos-vui-task-columns
  '((:id title :label "Task" :type :text :min-width 22 :max-width 36 :editable t :priority 1)
    (:id todo :label "State" :type :enum :min-width 9 :editable t :choices ("TODO" "NEXT" "WAITING" "SOMEDAY" "DONE" "CANCELLED") :priority 1)
    (:id priority :label "Prio" :type :enum :min-width 6 :align :center :editable t :choices ("A" "B" "C" "D") :priority 2)
    (:id project :label "Project" :type :text :min-width 14 :max-width 20 :editable nil :priority 2)
    (:id deadline :label "Deadline" :type :date :min-width 17 :editable t :prop "DEADLINE" :priority 1)
    (:id scheduled :label "Sched" :type :date :min-width 12 :editable t :prop "SCHEDULED" :priority 3)
    (:id effort :label "Effort" :type :duration :min-width 8 :align :right :editable t :prop "EFFORT" :priority 2)
    (:id remaining :label "Left" :type :duration :min-width 7 :align :right :editable t :priority 1)
    (:id work_mode :label "Mode" :type :enum :min-width 8 :editable t :prop "WORK_MODE" :choices ("Deep" "Shallow" "Errand" "Social") :priority 2)
    (:id impact :label "Impact" :type :enum :min-width 8 :editable t :prop "IMPACT" :choices ("High" "Medium" "Low") :priority 3)
    (:id status_badge :label "Clarity" :type :badge :min-width 11 :editable nil :priority 1)
    (:id agent :label "Agent" :type :badge :min-width 10 :editable nil :priority 3)
    (:id tags :label "Tags" :type :multi-select :min-width 10 :max-width 16 :editable nil :priority 4))
  "Default typed column definitions for the `#task' database.")

(defconst my/lifeos-vui-project-columns
  '((:id title :label "Project" :type :text :min-width 22 :max-width 34 :editable t :priority 1)
    (:id todo :label "State" :type :enum :min-width 9 :editable t :choices ("TODO" "NEXT" "WAITING" "SOMEDAY" "DONE" "CANCELLED") :priority 2)
    (:id deadline :label "Deadline" :type :date :min-width 17 :editable t :prop "DEADLINE" :priority 1)
    (:id progress :label "Progress" :type :progress :min-width 14 :editable nil :priority 1)
    (:id left :label "Left" :type :duration :min-width 7 :align :right :editable nil :priority 1)
    (:id project_effort :label "Envelope" :type :duration :min-width 9 :align :right :editable t :prop "PROJECT_EFFORT" :priority 2)
    (:id definition :label "Def" :type :badge :min-width 11 :editable nil :priority 1)
    (:id feasibility :label "Proof" :type :badge :min-width 12 :editable nil :priority 1)
    (:id spec_progress :label "Spec Kit" :type :badge :min-width 12 :editable nil :priority 2)
    (:id default_work_mode :label "Mode" :type :enum :min-width 8 :editable t :prop "DEFAULT_WORK_MODE" :choices ("Deep" "Shallow" "Errand" "Social") :priority 3)
    (:id confidence :label "Conf" :type :enum :min-width 7 :editable t :prop "ESTIMATE_CONFIDENCE" :choices ("High" "Medium" "Low") :priority 3))
  "Default typed column definitions for the `#project' database.")

(defconst my/lifeos-vui-spec-columns
  '((:id repo :label "Repo" :type :text :min-width 16 :max-width 22 :editable nil :priority 1)
    (:id feature :label "Feature" :type :text :min-width 22 :max-width 36 :editable nil :priority 1)
    (:id stage :label "Stage" :type :badge :min-width 10 :editable nil :priority 1)
    (:id progress :label "Tasks" :type :progress :min-width 15 :editable nil :priority 1)
    (:id next_task :label "Next Open Task" :type :text :min-width 20 :max-width 38 :editable nil :priority 2)
    (:id org_project :label "Org Project" :type :text :min-width 16 :max-width 22 :editable nil :priority 2)
    (:id agent :label "Agent" :type :badge :min-width 10 :editable nil :priority 3))
  "Default typed column definitions for the global GitHub Spec Kit database.")

(defconst my/lifeos-vui-agent-columns
  '((:id task :label "Task / Spec" :type :text :min-width 22 :max-width 36 :editable nil :priority 1)
    (:id status :label "Status" :type :badge :min-width 12 :editable nil :priority 1)
    (:id harness :label "Harness" :type :text :min-width 12 :editable nil :priority 1)
    (:id branch :label "Branch" :type :text :min-width 18 :max-width 26 :editable nil :priority 2)
    (:id usage :label "Usage" :type :text :min-width 12 :editable nil :priority 2)
    (:id diff_summary :label "Diff / Review" :type :badge :min-width 16 :editable nil :priority 1)
    (:id workspace :label "Space" :type :text :min-width 18 :max-width 24 :editable nil :priority 2))
  "Default typed column definitions for the active Agents & Delegations database.")

;;; Parsing & Formatting Helpers

(defun my/lifeos-vui-parse-duration (value)
  "Parse VALUE (`H:MM', integer minutes, or string) into integer minutes or nil."
  (cond
   ((null value) nil)
   ((integerp value) value)
   ((numberp value) (round value))
   ((stringp value)
    (let ((s (string-trim value)))
      (cond
       ((string-empty-p s) nil)
       ((string-match "\\`\\([0-9]+\\):\\([0-9]\\{2\\}\\)\\'" s)
        (+ (* 60 (string-to-number (match-string 1 s)))
           (string-to-number (match-string 2 s))))
       ((string-match "\\`\\([0-9]+\\)m\\'" s)
        (string-to-number (match-string 1 s)))
       ((string-match "\\`\\([0-9]+\\(?:\\.[0-9]+\\)?\\)h\\'" s)
        (round (* 60.0 (string-to-number (match-string 1 s)))))
       ((string-match "\\`[0-9]+\\'" s)
        (string-to-number s))
       (t nil))))
   (t nil)))

(defun my/lifeos-vui-format-duration (minutes)
  "Format integer MINUTES as `H:MM', or `\"\"' when nil."
  (if (and (numberp minutes) (>= minutes 0))
      (format "%d:%02d" (/ (round minutes) 60) (mod (round minutes) 60))
    ""))

(defun my/lifeos-vui-normalize-date (value)
  "Extract ISO `YYYY-MM-DD' date string from Org timestamp, encoded time, or string VALUE."
  (cond
   ((and (stringp value)
         (string-match "\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)" value))
    (match-string 1 value))
   ((and (consp value) (integerp (car value)))
    (ignore-errors (format-time-string "%Y-%m-%d" value)))
   (t nil)))

(defun my/lifeos-vui-days-until (date-str &optional today-str)
  "Return signed integer days from TODAY-STR (default today) to DATE-STR."
  (when-let* ((iso (my/lifeos-vui-normalize-date date-str))
              (today (or today-str (format-time-string "%Y-%m-%d"))))
    (- (time-to-days (date-to-time (concat iso " 00:00:00")))
       (time-to-days (date-to-time (concat today " 00:00:00"))))))

(defun my/lifeos-vui-deadline-bucket (date-str &optional today-str)
  "Classify DATE-STR into a human deadline bucket."
  (let ((days (my/lifeos-vui-days-until date-str today-str)))
    (cond
     ((null days) "No Deadline")
     ((< days 0) "Overdue")
     ((= days 0) "Today")
     ((<= days 7) "Next 7 Days")
     (t "Later"))))

(defun my/lifeos-vui-infer-column-type (prop-name)
  "Infer column type keyword from Org property name PROP-NAME."
  (let ((up (upcase (format "%s" prop-name))))
    (cond
     ((member up '("DEADLINE" "SCHEDULED" "CLOSED" "DATE" "RENEWAL" "DUE")) :date)
     ((or (string-match-p "EFFORT\\|DURATION\\|CHUNK\\|MINUTES" up)) :duration)
     ((member up '("TODO" "STATE" "STATUS" "WORK_MODE" "DEFAULT_WORK_MODE"
                   "IMPACT" "PRIORITY" "ESTIMATE_CONFIDENCE")) :enum)
     ((string-match-p "COST\\|PRICE\\|AMOUNT\\|COUNT\\|SCORE" up) :number)
     (t :text))))

;;; Schema Discovery & Resolution

(defun my/lifeos-vui-database-columns (db-id &optional rows)
  "Return list of column specs for database DB-ID.
For generic tag databases (`tag:<name>'), auto-discovers Org properties from ROWS."
  (cond
   ((eq db-id 'tasks) my/lifeos-vui-task-columns)
   ((eq db-id 'projects) my/lifeos-vui-project-columns)
   ((eq db-id 'specs) my/lifeos-vui-spec-columns)
   ((eq db-id 'agents) my/lifeos-vui-agent-columns)
   (t
    (let ((base (list
                 '(:id title :label "Title" :type :text :min-width 22 :max-width 42 :editable t :priority 1)
                 '(:id todo :label "State" :type :enum :width 9 :editable t :choices ("TODO" "NEXT" "WAITING" "SOMEDAY" "DONE" "CANCELLED") :priority 1)
                 '(:id deadline :label "Deadline" :type :date :width 11 :editable t :prop "DEADLINE" :priority 2)))
          (seen (make-hash-table :test #'equal))
          (extra nil))
      (dolist (skip '("ID" "CATEGORY" "DEADLINE" "SCHEDULED" "CLOSED" "TODO" "ITEM" "TAGS" "ALLTAGS" "FILE" "BLOCKED" "PRIORITY"))
        (puthash skip t seen))
      (dolist (row rows)
        (let ((props (plist-get row :raw-properties)))
          (while props
            (let* ((raw-k (pop props))
                   (_val (pop props))
                   (name (upcase (string-remove-prefix ":" (format "%s" raw-k)))))
              (unless (or (string-empty-p name) (gethash name seen))
                (puthash name t seen)
                (push (list :id (intern (downcase name))
                            :label (capitalize (replace-regexp-in-string "_" " " (downcase name)))
                            :type (my/lifeos-vui-infer-column-type name)
                            :width 14
                            :editable t
                            :prop name
                            :priority 2)
                      extra))))))
      (append base (nreverse extra)
              (list '(:id tags :label "Tags" :type :multi-select :width 14 :editable nil :priority 3)))))))

;;; Hydration from Supertag + LifeOS Analysis + Solver

(defun my/lifeos-vui--prop (plist key)
  "Read KEY (string or keyword, case-insensitive) from Org property PLIST."
  (let ((target (upcase (string-remove-prefix ":" (format "%s" key))))
        (cursor plist)
        (found nil))
    (while (and cursor (not found))
      (let ((k (pop cursor))
            (v (pop cursor)))
        (when (string-equal (upcase (string-remove-prefix ":" (format "%s" k))) target)
          (setq found v))))
    found))

(defun my/lifeos-vui--solver-project-proof (project-id)
  "Return solver proof label for PROJECT-ID from cached solver result, or nil."
  (when (and project-id (boundp 'my/lifeos-solver-last-good-result) my/lifeos-solver-last-good-result)
    (let* ((projects (plist-get my/lifeos-solver-last-good-result :projects))
           (entry (seq-find (lambda (p) (equal (plist-get p :id) project-id)) projects)))
      (when entry
        (or (plist-get entry :portfolioStatus)
            (plist-get entry :isolatedStatus)
            (plist-get entry :status))))))

(defun my/lifeos-vui--hydrate-task-from-record (record analysis-by-id)
  "Convert a `lifeos-planning' task RECORD into a unified VUI table row plist."
  (let* ((id (plist-get record :id))
         (owner-id (or (plist-get record :project-id)
                       (plist-get record :owner-project-id)))
         (owner (and owner-id analysis-by-id (gethash owner-id analysis-by-id)))
         (diags (or (plist-get record :diagnostics)
                    (plist-get record :findings)))
         (err-count (length (seq-filter (lambda (f) (eq (plist-get f :severity) 'error)) diags)))
         (eligible (if (plist-member record :eligible)
                       (plist-get record :eligible)
                     (= err-count 0)))
         (targets (plist-get record :targets))
         (blocked (or (plist-get record :blocked-p)
                      (and targets analysis-by-id
                           (seq-some (lambda (tid)
                                       (let ((dep (gethash tid analysis-by-id)))
                                         (and dep (not (member (plist-get dep :state) '("DONE" "CANCELLED"))))))
                                     targets))))
         (todo (or (plist-get record :state) ""))
         (effort-min (or (plist-get record :effort-minutes)
                         (my/lifeos-vui-parse-duration (plist-get record :effort))
                         (my/lifeos-vui-parse-duration (plist-get record :original-effort))
                         (plist-get record :minutes)))
         (rem-min (or (plist-get record :remaining-minutes)
                      (plist-get record :minutes)
                      (and (numberp (plist-get record :balance))
                           (> (plist-get record :balance) 0)
                           (plist-get record :balance))
                      effort-min))
         (needs-groom (or (not eligible)
                          (> err-count 0)
                          (null effort-min)
                          (string-empty-p (or (plist-get record :work-mode) ""))
                          (string-empty-p (or (plist-get record :impact) ""))))
         (badge (cond
                 ((member todo '("DONE" "CANCELLED")) "DONE")
                 ((> err-count 0) (format "GROOM (%d)" err-count))
                 ((not eligible) "GROOM")
                 (blocked "BLOCKED")
                 ((null effort-min) "NO EFFORT")
                 (t "READY")))
         (raw-props (plist-get record :properties))
         (marker (plist-get record :marker))
         (file (or (plist-get record :file)
                   (and (markerp marker) (buffer-live-p (marker-buffer marker))
                        (buffer-file-name (marker-buffer marker)))))
         (agent-state (or (my/lifeos-vui--prop raw-props "AGENT_STATUS")
                          (when (my/lifeos-vui--prop raw-props "AGENT_BRANCH") "DELEGATED")
                          "")))
    (list :id (or id (format "row-%s" (sxhash record)))
          :kind 'task
          :title (or (plist-get record :title) "")
          :todo todo
          :priority (or (plist-get record :priority) "")
          :project (or (plist-get record :project-title)
                       (and owner (plist-get owner :title))
                       (plist-get record :owner-project-title)
                       "")
          :owner-project-id owner-id
          :deadline (my/lifeos-vui-normalize-date (plist-get record :deadline))
          :scheduled (my/lifeos-vui-normalize-date (plist-get record :scheduled))
          :effort effort-min
          :remaining rem-min
          :work_mode (or (plist-get record :work-mode) "")
          :impact (or (plist-get record :impact) "")
          :status_badge badge
          :needs-grooming-p needs-groom
          :blocked-p (and blocked t)
          :agent agent-state
          :tags (plist-get record :tags)
          :file file
          :marker marker
          :raw-properties raw-props)))

(defun my/lifeos-vui--hydrate-project-from-summary (summary &optional project-rec)
  "Convert `lifeos-planning' SUMMARY and optional PROJECT-REC into a VUI row plist."
  (let* ((id (or (and project-rec (plist-get project-rec :id))
                 (plist-get summary :id)
                 (plist-get summary :project-key)))
         (title (or (and project-rec (plist-get project-rec :title))
                    (plist-get summary :project-title)
                    (plist-get summary :title)
                    ""))
         (state (or (and project-rec (plist-get project-rec :state))
                    (plist-get summary :state)
                    ""))
         (deadline (or (and project-rec (plist-get project-rec :deadline))
                       (plist-get summary :deadline)))
         (done (or (plist-get summary :done-count) 0))
         (total (or (plist-get summary :total-count) 0))
         (pct (if (> total 0) (round (* 100.0 (/ (float done) total))) 0))
         (left-min (or (plist-get summary :left-minutes)
                       (plist-get summary :remaining-minutes)
                       0))
         (env-min (my/lifeos-vui-parse-duration
                   (or (and project-rec (plist-get project-rec :project-effort))
                       (plist-get summary :project-effort))))
         (def-status (or (plist-get summary :definition-status)
                         (cond
                          ((and deadline env-min (= (length (plist-get summary :unknown-records)) 0))
                           (if (> total 0) "DETAILED" "COARSE"))
                          ((and deadline (> total 0) (= (length (plist-get summary :unknown-records)) 0))
                           "DETAILED")
                          (t "INCOMPLETE"))))
         (proof (or (my/lifeos-vui--solver-project-proof id)
                    (plist-get summary :feasibility)
                    "UNKNOWN"))
         (raw-props (or (and project-rec (plist-get project-rec :properties))
                        (plist-get summary :properties)))
         (marker (or (and project-rec (plist-get project-rec :marker))
                     (plist-get summary :marker)))
         (file (or (and project-rec (plist-get project-rec :file))
                   (plist-get summary :file)
                   (and (markerp marker) (buffer-live-p (marker-buffer marker))
                        (buffer-file-name (marker-buffer marker)))))
         (spec-ref (or (plist-get summary :spec-feature)
                       (my/lifeos-vui--prop raw-props "SPEC_FEATURE")))
         (spec-prog (if (and spec-ref (fboundp 'my/lifeos-speckit-feature-progress))
                        (or (my/lifeos-speckit-feature-progress spec-ref) spec-ref)
                      (or spec-ref ""))))
    (list :id (or id (format "proj-%s" (sxhash summary)))
          :kind 'project
          :title title
          :todo state
          :deadline (my/lifeos-vui-normalize-date deadline)
          :progress (list :done done :total total :pct pct)
          :left left-min
          :project_effort env-min
          :definition (format "%s" def-status)
          :feasibility (format "%s" proof)
          :spec_progress spec-prog
          :spec-feature spec-ref
          :default_work_mode (or (and project-rec (plist-get project-rec :default-work-mode))
                                 (plist-get summary :default-work-mode)
                                 "")
          :confidence (or (and project-rec (plist-get project-rec :estimate-confidence))
                          (plist-get summary :estimate-confidence)
                          "")
          :needs-grooming-p (string-equal (upcase (format "%s" def-status)) "INCOMPLETE")
          :tags (or (and project-rec (plist-get project-rec :tags))
                    (plist-get summary :tags))
          :file file
          :marker marker
          :raw-properties raw-props)))

(defun my/lifeos-vui--hydrate-generic-tag-rows (tag-name)
  "Hydrate rows for arbitrary Supertag TAG-NAME via Supertag store."
  (when (and (boundp 'supertag--initialized) supertag--initialized
             (fboundp 'supertag-query-node-ids-by-tag))
    (let ((ids (ignore-errors (supertag-query-node-ids-by-tag tag-name t)))
          (rows nil))
      (dolist (id ids)
        (when-let* ((node (and (fboundp 'supertag-node-get) (supertag-node-get id))))
          (let* ((props (plist-get node :properties))
                 (row (list :id id
                            :kind 'generic
                            :tag tag-name
                            :title (or (plist-get node :title) "")
                            :todo (or (plist-get node :todo)
                                      (my/lifeos-vui--prop props "TODO")
                                      "")
                            :deadline (my/lifeos-vui-normalize-date
                                       (or (plist-get node :deadline)
                                           (my/lifeos-vui--prop props "DEADLINE")))
                            :scheduled (my/lifeos-vui-normalize-date
                                        (or (plist-get node :scheduled)
                                            (my/lifeos-vui--prop props "SCHEDULED")))
                            :tags (plist-get node :tags)
                            :file (plist-get node :file)
                            :marker (and (fboundp 'supertag-node-location-find)
                                         (ignore-errors (supertag-node-location-find id)))
                            :raw-properties props)))
            ;; Flatten raw Org properties onto row plist for uniform filter/sort
            (let ((cursor props))
              (while cursor
                (let* ((k (pop cursor))
                       (v (pop cursor))
                       (sym (intern (concat ":" (downcase (string-remove-prefix ":" (format "%s" k)))))))
                  (unless (plist-member row sym)
                    (setq row (plist-put row sym v))))))
            (push row rows))))
      (nreverse rows))))

(defun my/lifeos-vui-store-rows (db-id)
  "Return list of hydrated row plists for database DB-ID.
DB-ID may be `tasks', `projects', `specs', `agents', a custom provider symbol,
or a cons `(tag . \"tagname\")' for any Supertag."
  (cond
   ((alist-get db-id my/lifeos-vui-custom-providers)
    (funcall (alist-get db-id my/lifeos-vui-custom-providers)))
   ((eq db-id 'specs)
    (if (fboundp 'my/lifeos-speckit-rows) (my/lifeos-speckit-rows) nil))
   ((eq db-id 'agents)
    (if (fboundp 'my/lifeos-delegate-rows) (my/lifeos-delegate-rows) nil))
   ((and (consp db-id) (eq (car db-id) 'tag))
    (my/lifeos-vui--hydrate-generic-tag-rows (cdr db-id)))
   ((eq db-id 'tasks)
    (let* ((cache (and (boundp 'my/lifeos-project-analysis-cache)
                       my/lifeos-project-analysis-cache))
           (analysis (or (plist-get cache :analysis)
                         (and (fboundp 'my/lifeos-graph-analysis)
                              (ignore-errors (my/lifeos-graph-analysis)))))
           (records (or (plist-get analysis :all-records)
                        (plist-get analysis :records)))
           (by-id (plist-get analysis :by-id)))
      (if records
          (mapcar (lambda (r) (my/lifeos-vui--hydrate-task-from-record r by-id))
                  (seq-filter (lambda (r) (not (eq (plist-get r :kind) 'project))) records))
        (my/lifeos-vui--hydrate-generic-tag-rows "task"))))
   ((eq db-id 'projects)
    (let* ((cache (and (boundp 'my/lifeos-project-analysis-cache)
                       my/lifeos-project-analysis-cache))
           (analysis (or (plist-get cache :analysis)
                         (and (fboundp 'my/lifeos-graph-analysis)
                              (ignore-errors (my/lifeos-graph-analysis)))))
           (projects (plist-get analysis :projects))
           (summaries (plist-get cache :summaries))
           (out nil))
      (cond
       (projects
        (mapcar (lambda (proj)
                  (let ((sum (and (hash-table-p summaries)
                                  (gethash (plist-get proj :key) summaries))))
                    (my/lifeos-vui--hydrate-project-from-summary sum proj)))
                projects))
       ((hash-table-p summaries)
        (maphash (lambda (_k v) (push (my/lifeos-vui--hydrate-project-from-summary v) out))
                 summaries)
        (nreverse out))
       ((listp summaries)
        (mapcar #'my/lifeos-vui--hydrate-project-from-summary summaries))
       (t (my/lifeos-vui--hydrate-generic-tag-rows "project")))))
   (t nil)))

;;; Pure Filtering, Search, Sorting & Grouping Pipeline

(defun my/lifeos-vui-row-value (row col-id)
  "Extract value for column COL-ID from ROW plist."
  (let ((key (if (keywordp col-id) col-id (intern (concat ":" (symbol-name col-id))))))
    (plist-get row key)))

(defun my/lifeos-vui--empty-p (val)
  "Return non-nil when cell VAL is logically empty."
  (or (null val)
      (and (stringp val) (string-blank-p val))
      (and (listp val) (null val))))

(defun my/lifeos-vui--filter-match-p (row filter &optional today-str)
  "Return non-nil if ROW satisfies single FILTER plist `(:col :op :val)'."
  (let* ((col (plist-get filter :col))
         (op (plist-get filter :op))
         (target (plist-get filter :val))
         (val (my/lifeos-vui-row-value row col)))
    (pcase op
      ('eq (equal (downcase (format "%s" (or val "")))
                  (downcase (format "%s" (or target "")))))
      ('neq (not (equal (downcase (format "%s" (or val "")))
                        (downcase (format "%s" (or target ""))))))
      ('contains (and (not (my/lifeos-vui--empty-p val))
                      (string-match-p (regexp-quote (format "%s" target))
                                      (format "%s" val))))
      ('empty (my/lifeos-vui--empty-p val))
      ('not-empty (not (my/lifeos-vui--empty-p val)))
      ('in (let ((val-s (downcase (format "%s" (or val "")))))
             (seq-some (lambda (item)
                         (string-equal val-s (downcase (format "%s" item))))
                       target)))
      ('not-in (let ((val-s (downcase (format "%s" (or val "")))))
                 (not (seq-some (lambda (item)
                                  (string-equal val-s (downcase (format "%s" item))))
                                target))))
      ('before (let ((a (my/lifeos-vui-normalize-date val))
                     (b (my/lifeos-vui-normalize-date target)))
                 (and a b (string< a b))))
      ('after (let ((a (my/lifeos-vui-normalize-date val))
                    (b (my/lifeos-vui-normalize-date target)))
                (and a b (string> a b))))
      ('within-days (let ((days (my/lifeos-vui-days-until val today-str)))
                      (and days (<= days (if (numberp target) target (string-to-number (format "%s" target)))))))
      ('lt (let ((a (my/lifeos-vui-parse-duration val))
                 (b (my/lifeos-vui-parse-duration target)))
             (and a b (< a b))))
      ('gt (let ((a (my/lifeos-vui-parse-duration val))
                 (b (my/lifeos-vui-parse-duration target)))
             (and a b (> a b))))
      ('has-tag (let ((tags (plist-get row :tags))
                      (want (downcase (format "%s" target))))
                  (seq-some (lambda (tg) (string-equal (downcase (format "%s" tg)) want))
                            (if (listp tags) tags (list tags)))))
      ('needs-grooming (and (plist-get row :needs-grooming-p) t))
      ('is-active (not (member (upcase (format "%s" (or (plist-get row :todo) "")))
                               '("DONE" "CANCELLED" "SOMEDAY"))))
      ('unblocked (not (plist-get row :blocked-p)))
      (_ t))))

(defun my/lifeos-vui--search-match-p (row query)
  "Return non-nil when ROW matches free-text search QUERY (space-separated tokens)."
  (if (or (null query) (string-blank-p query))
      t
    (let* ((haystack (downcase
                      (string-join
                       (delq nil
                             (list (format "%s" (or (plist-get row :title) ""))
                                   (format "%s" (or (plist-get row :project) ""))
                                   (format "%s" (or (plist-get row :repo) ""))
                                   (format "%s" (or (plist-get row :feature) ""))
                                   (format "%s" (or (plist-get row :task) ""))
                                   (format "%s" (or (plist-get row :work_mode) ""))
                                   (format "%s" (or (plist-get row :todo) ""))
                                   (mapconcat (lambda (x) (format "%s" x))
                                              (or (plist-get row :tags) nil) " ")))
                       " ")))
           (tokens (split-string (downcase (string-trim query)) "[[:space:]]+" t)))
      (cl-every (lambda (tok) (string-match-p (regexp-quote tok) haystack)) tokens))))

(defun my/lifeos-vui-filter-rows (rows filters &optional search-query today-str)
  "Filter ROWS by composable FILTERS list and optional SEARCH-QUERY."
  (seq-filter
   (lambda (row)
     (and (my/lifeos-vui--search-match-p row search-query)
          (cl-every (lambda (flt) (my/lifeos-vui--filter-match-p row flt today-str))
                    filters)))
   rows))

(defun my/lifeos-vui--compare-values (a b col-spec)
  "Compare values A and B according to COL-SPEC type.
Returns -1 if A < B, 0 if equal, 1 if A > B.  Empty values always return nil
so callers can sort empty cells last regardless of direction."
  (let ((a-empty (my/lifeos-vui--empty-p a))
        (b-empty (my/lifeos-vui--empty-p b))
        (type (or (plist-get col-spec :type) :text))
        (col-id (plist-get col-spec :id)))
    (cond
     ((and a-empty b-empty) 0)
     (a-empty 'empty-a)
     (b-empty 'empty-b)
     ((eq type :date)
      (let ((da (or (my/lifeos-vui-normalize-date a) (format "%s" a)))
            (db (or (my/lifeos-vui-normalize-date b) (format "%s" b))))
        (cond ((string< da db) -1) ((string> da db) 1) (t 0))))
     ((eq type :duration)
      (let ((na (my/lifeos-vui-parse-duration a))
            (nb (my/lifeos-vui-parse-duration b)))
        (cond ((and (null na) (null nb)) 0)
              ((null na) 'empty-a)
              ((null nb) 'empty-b)
              ((< na nb) -1) ((> na nb) 1) (t 0))))
     ((eq type :number)
      (let ((na (if (numberp a) a (string-to-number (format "%s" a))))
            (nb (if (numberp b) b (string-to-number (format "%s" b)))))
        (cond ((< na nb) -1) ((> na nb) 1) (t 0))))
     ((eq type :progress)
      (let ((pa (or (and (listp a) (plist-get a :pct)) 0))
            (pb (or (and (listp b) (plist-get b :pct)) 0)))
        (cond ((< pa pb) -1) ((> pa pb) 1) (t 0))))
     ((eq type :enum)
      (let* ((order (cond
                     ((eq col-id 'todo) my/lifeos-vui-todo-order)
                     ((eq col-id 'priority) my/lifeos-vui-priority-order)
                     ((eq col-id 'impact) my/lifeos-vui-impact-order)
                     (t (plist-get col-spec :choices))))
             (ia (cl-position (format "%s" a) order :test #'string-equal))
             (ib (cl-position (format "%s" b) order :test #'string-equal)))
        (cond
         ((and ia ib) (cond ((< ia ib) -1) ((> ia ib) 1) (t 0)))
         (ia -1)
         (ib 1)
         (t (let ((sa (downcase (format "%s" a)))
                  (sb (downcase (format "%s" b))))
              (cond ((string< sa sb) -1) ((string> sa sb) 1) (t 0)))))))
     (t
      (let ((sa (downcase (format "%s" a)))
            (sb (downcase (format "%s" b))))
        (cond ((string< sa sb) -1) ((string> sa sb) 1) (t 0)))))))

(defun my/lifeos-vui-sort-rows (rows sorts columns)
  "Return a new list of ROWS sorted by multi-column SORTS specs.
Each entry in SORTS is `(:col ID :dir :asc|:desc)'."
  (if (null sorts)
      (copy-sequence rows)
    (let ((col-map (make-hash-table :test #'eq)))
      (dolist (c columns) (puthash (plist-get c :id) c col-map))
      (sort (copy-sequence rows)
            (lambda (left right)
              (cl-block cmp
                (dolist (spec sorts)
                  (let* ((col-id (plist-get spec :col))
                         (dir (or (plist-get spec :dir) :asc))
                         (col-spec (or (gethash col-id col-map) (list :id col-id :type :text)))
                         (res (my/lifeos-vui--compare-values
                               (my/lifeos-vui-row-value left col-id)
                               (my/lifeos-vui-row-value right col-id)
                               col-spec)))
                    (cond
                     ((eq res 'empty-a) (cl-return-from cmp nil))
                     ((eq res 'empty-b) (cl-return-from cmp t))
                     ((and (integerp res) (/= res 0))
                      (cl-return-from cmp (if (eq dir :desc) (> res 0) (< res 0)))))))
                nil))))))

(defun my/lifeos-vui-group-rows (rows group-col &optional today-str)
  "Group ROWS by GROUP-COL (or `deadline-bucket').
Returns a list of group plists:
`(:key LABEL :rows LIST :count N :remaining-minutes M :done-count D :ungroomed-count U)'."
  (if (null group-col)
      (list (list :key nil :rows rows :count (length rows)
                  :remaining-minutes (cl-loop for r in rows sum (or (my/lifeos-vui-parse-duration (plist-get r :remaining))
                                                                    (my/lifeos-vui-parse-duration (plist-get r :left))
                                                                    0))
                  :done-count (cl-count-if (lambda (r) (equal (plist-get r :todo) "DONE")) rows)
                  :ungroomed-count (cl-count-if (lambda (r) (plist-get r :needs-grooming-p)) rows)))
    (let ((buckets (make-hash-table :test #'equal))
          (order nil))
      (dolist (row rows)
        (let* ((raw (if (eq group-col 'deadline-bucket)
                        (my/lifeos-vui-deadline-bucket (plist-get row :deadline) today-str)
                      (my/lifeos-vui-row-value row group-col)))
               (label (if (my/lifeos-vui--empty-p raw) "(None)" (format "%s" raw))))
          (unless (gethash label buckets)
            (push label order))
          (puthash label (cons row (gethash label buckets)) buckets)))
      (let ((keys (if (eq group-col 'deadline-bucket)
                      (seq-filter (lambda (k) (gethash k buckets))
                                  '("Overdue" "Today" "Next 7 Days" "Later" "No Deadline"))
                    (nreverse order))))
        (mapcar (lambda (k)
                  (let ((grows (nreverse (gethash k buckets))))
                    (list :key k
                          :rows grows
                          :count (length grows)
                          :remaining-minutes
                          (cl-loop for r in grows
                                   sum (or (my/lifeos-vui-parse-duration (plist-get r :remaining))
                                           (my/lifeos-vui-parse-duration (plist-get r :left))
                                           0))
                          :done-count (cl-count-if (lambda (r) (equal (plist-get r :todo) "DONE")) grows)
                          :ungroomed-count (cl-count-if (lambda (r) (plist-get r :needs-grooming-p)) grows))))
                keys)))))

;;; Synced `.eld` Saved Views Persistence

(defun my/lifeos-vui--views-file-path ()
  "Resolve the path to the synced `.eld' saved-views file."
  (or my/lifeos-vui-views-file
      (expand-file-name "views.eld"
                        (if (and (boundp 'org-directory) org-directory)
                            org-directory
                          "~/Work/lifeos"))))

(defconst my/lifeos-vui-default-views
  '((tasks
     ((:id actionable :label "Actionable"
       :filters ((:col todo :op is-active) (:col blocked-p :op unblocked))
       :sorts ((:col deadline :dir :asc) (:col priority :dir :asc) (:col remaining :dir :asc))
       :group-by nil)
      (:id groom :label "Needs Grooming"
       :filters ((:col todo :op is-active) (:col status_badge :op needs-grooming))
       :sorts ((:col deadline :dir :asc) (:col title :dir :asc))
       :group-by nil)
      (:id by-project :label "By Project"
       :filters ((:col todo :op is-active))
       :sorts ((:col deadline :dir :asc) (:col priority :dir :asc))
       :group-by project)
      (:id deadlines :label "Deadlines"
       :filters ((:col todo :op is-active) (:col deadline :op not-empty))
       :sorts ((:col deadline :dir :asc) (:col priority :dir :asc))
       :group-by deadline-bucket)
      (:id all :label "All Tasks"
       :filters nil
       :sorts ((:col deadline :dir :asc) (:col todo :dir :asc))
       :group-by nil)))
    (projects
     ((:id active :label "Active Portfolio"
       :filters ((:col todo :op is-active))
       :sorts ((:col deadline :dir :asc) (:col title :dir :asc))
       :group-by nil)
      (:id incomplete :label "Needs Grooming"
       :filters ((:col todo :op is-active) (:col definition :op needs-grooming))
       :sorts ((:col deadline :dir :asc))
       :group-by nil)
      (:id all :label "All Projects"
       :filters nil
       :sorts ((:col deadline :dir :asc) (:col title :dir :asc))
       :group-by nil)))
    (specs
     ((:id active :label "All Features"
       :filters nil
       :sorts ((:col repo :dir :asc) (:col feature :dir :asc))
       :group-by repo)
      (:id in-progress :label "In Progress"
       :filters ((:col stage :op neq :val "Converged"))
       :sorts ((:col repo :dir :asc) (:col feature :dir :asc))
       :group-by nil)))
    (agents
     ((:id active :label "Active & Recent"
       :filters nil
       :sorts ((:col status :dir :asc) (:col task :dir :asc))
       :group-by nil))))
  "Built-in default saved views per database.")

(defun my/lifeos-vui-load-saved-views-file ()
  "Read persisted views alist from `my/lifeos-vui--views-file-path', or nil."
  (let ((path (my/lifeos-vui--views-file-path)))
    (when (and path (file-readable-p path))
      (condition-case err
          (with-temp-buffer
            (insert-file-contents path)
            (goto-char (point-min))
            (read (current-buffer)))
        (error
         (message "LifeOS views.eld read error (%s): %s" path (error-message-string err))
         nil)))))

(defun my/lifeos-vui-views-for-db (db-id)
  "Return merged list of built-in + user-saved views for DB-ID."
  (let* ((defaults (copy-tree (or (cadr (assq db-id my/lifeos-vui-default-views))
                                  '((:id all :label "All" :filters nil :sorts ((:col title :dir :asc)) :group-by nil)))))
         (saved-all (my/lifeos-vui-load-saved-views-file))
         (saved-db (alist-get db-id saved-all nil nil #'equal))
         (result defaults))
    (dolist (sv saved-db)
      (let* ((sv-id (plist-get sv :id))
             (existing (cl-position sv-id result :key (lambda (v) (plist-get v :id)) :test #'equal)))
        (if existing
            (setf (nth existing result) sv)
          (setq result (append result (list sv))))))
    result))

(defun my/lifeos-vui-save-view (db-id view-plist)
  "Persist VIEW-PLIST for DB-ID into the synced `.eld' file."
  (let* ((path (my/lifeos-vui--views-file-path))
         (dir (file-name-directory path))
         (all (or (my/lifeos-vui-load-saved-views-file) nil))
         (existing-db (alist-get db-id all nil nil #'equal))
         (sv-id (plist-get view-plist :id))
         (updated-db (let ((copy (copy-sequence existing-db))
                           (idx (cl-position sv-id existing-db :key (lambda (v) (plist-get v :id)) :test #'equal)))
                       (if idx
                           (progn (setf (nth idx copy) view-plist) copy)
                         (append copy (list view-plist))))))
    (unless (file-directory-p dir)
      (make-directory dir t))
    (setf (alist-get db-id all nil nil #'equal) updated-db)
    (with-temp-file path
      (insert ";; -*- mode: emacs-lisp; lexical-binding: t -*-\n")
      (insert ";; LifeOS saved views (auto-managed, Git/Synctrain friendly)\n")
      (let ((print-length nil) (print-level nil))
        (pp all (current-buffer))))
    (run-hooks 'my/lifeos-vui-store-changed-hook)
    view-plist))

;;; Atomic Org Write-Back Adapters

(defun my/lifeos-vui--with-row-org-heading (row fn)
  "Execute FN with point at ROW's authoritative Org heading and save buffer."
  (let* ((marker (plist-get row :marker))
         (id (plist-get row :id))
         (file (plist-get row :file))
         (loc (cond
               ((and (markerp marker) (buffer-live-p (marker-buffer marker)))
                marker)
               ((and id (fboundp 'supertag-node-location-find))
                (ignore-errors (supertag-node-location-find id)))
               ((and id (fboundp 'org-id-find))
                (ignore-errors (org-id-find id t)))
               (t nil))))
    (cond
     ((and (markerp loc) (buffer-live-p (marker-buffer loc)))
      (with-current-buffer (marker-buffer loc)
        (save-excursion
          (goto-char loc)
          (org-back-to-heading t)
          (prog1 (funcall fn)
            (when buffer-file-name
              (save-buffer))))))
     ((and file (file-exists-p file) id)
      (let ((buf (find-file-noselect file)))
        (with-current-buffer buf
          (save-excursion
            (goto-char (point-min))
            (unless (re-search-forward (concat ":ID:[ \t]+" (regexp-quote id)) nil t)
              (user-error "Cannot locate Org heading for ID %s" id))
            (org-back-to-heading t)
            (prog1 (funcall fn)
              (save-buffer))))))
     (t (user-error "Row %s has no writable Org source location" (or id (plist-get row :title)))))))

(defun my/lifeos-vui-store-set-field (row col-spec value)
  "Write VALUE for COL-SPEC back to ROW's authoritative Org heading.
Uses `supertag-service-org-*' when active, falling back cleanly to live
Org marker edits.  Returns VALUE."
  (let* ((col-id (if (listp col-spec) (plist-get col-spec :id) col-spec))
         (prop-name (and (listp col-spec) (plist-get col-spec :prop)))
         (node-id (plist-get row :id))
         (use-supertag (and node-id
                            (boundp 'supertag--initialized) supertag--initialized
                            (fboundp 'supertag-node-get)
                            (supertag-node-get node-id))))
    (cond
     ((eq col-id 'todo)
      (if (and use-supertag (fboundp 'supertag-service-org-set-todo-state))
          (supertag-service-org-set-todo-state node-id (if (my/lifeos-vui--empty-p value) "" value))
        (my/lifeos-vui--with-row-org-heading
         row (lambda () (org-todo (if (my/lifeos-vui--empty-p value) 'none value))))))
     ((eq col-id 'priority)
      (my/lifeos-vui--with-row-org-heading
       row (lambda ()
             (if (my/lifeos-vui--empty-p value)
                 (org-priority ?\s)
               (org-priority (string-to-char (upcase (format "%s" value))))))))
     ((eq col-id 'title)
      (my/lifeos-vui--with-row-org-heading
       row (lambda () (org-edit-headline (format "%s" value)))))
     ((eq col-id 'remaining)
      (let ((mins (my/lifeos-vui-parse-duration value)))
        (my/lifeos-vui--with-row-org-heading
         row (lambda ()
               (if (and mins (fboundp 'my/lifeos-set-remaining-effort))
                   (my/lifeos-set-remaining-effort mins)
                 (org-entry-put nil "EFFORT" (if mins (my/lifeos-vui-format-duration mins) "")))))))
     ((memq col-id '(deadline scheduled))
      (let* ((pname (if (eq col-id 'deadline) "DEADLINE" "SCHEDULED"))
             (iso (my/lifeos-vui-normalize-date value)))
        (if (and use-supertag (fboundp 'supertag-service-org-set-property))
            (supertag-service-org-set-property node-id pname iso)
          (my/lifeos-vui--with-row-org-heading
           row (lambda ()
                 (if (eq col-id 'deadline)
                     (if iso (org-deadline nil iso) (org-deadline '(4)))
                   (if iso (org-schedule nil iso) (org-schedule '(4)))))))))
     (t
      (let* ((pname (or prop-name (upcase (symbol-name col-id))))
             (formatted (if (eq (and (listp col-spec) (plist-get col-spec :type)) :duration)
                            (let ((m (my/lifeos-vui-parse-duration value)))
                              (when m (my/lifeos-vui-format-duration m)))
                          (unless (my/lifeos-vui--empty-p value)
                            (format "%s" value)))))
        (if (and use-supertag (fboundp 'supertag-service-org-set-property))
            (supertag-service-org-set-property node-id pname formatted)
          (my/lifeos-vui--with-row-org-heading
           row (lambda ()
                 (if formatted
                     (org-entry-put nil pname formatted)
                   (org-entry-delete nil pname))))))))
    (when (fboundp 'my/lifeos-invalidate-project-analysis)
      (my/lifeos-invalidate-project-analysis))
    (run-hooks 'my/lifeos-vui-store-changed-hook)
    value))

(defun my/lifeos-vui-store-quick-dump (text &optional db-id initial-props target-file)
  "Zero-friction capture of TEXT into Org.
When DB-ID is nil, appends a clean heading to `inbox.org'.
When DB-ID is `tasks', `projects', or `(tag . NAME)', adds the corresponding
Supertag and writes INITIAL-PROPS alist `((\"PROP\" . \"VAL\") ...)'."
  (let* ((clean (string-trim (or text ""))))
    (when (string-empty-p clean)
      (user-error "Nothing to capture"))
    (let* ((file (or target-file
                     (expand-file-name my/lifeos-vui-default-capture-file
                                       (if (and (boundp 'org-directory) org-directory)
                                           org-directory
                                         "~/Work/lifeos"))))
           (tag-suffix (cond
                        ((eq db-id 'tasks) " #task")
                        ((eq db-id 'projects) " #project")
                        ((and (consp db-id) (eq (car db-id) 'tag))
                         (format " #%s" (cdr db-id)))
                        (t "")))
           (todo-prefix (if (or (eq db-id 'tasks) (eq db-id 'projects)) "TODO " ""))
           (dir (file-name-directory file))
           (new-id nil))
      (unless (file-directory-p dir)
        (make-directory dir t))
      (let ((buf (find-file-noselect file)))
        (with-current-buffer buf
          (save-excursion
            (goto-char (point-max))
            (unless (bolp) (insert "\n"))
            (insert (format "* %s%s%s\n" todo-prefix clean tag-suffix))
            (forward-line -1)
            (org-back-to-heading t)
            (setq new-id (org-id-get-create))
            (dolist (pair initial-props)
              (let ((k (upcase (format "%s" (car pair))))
                    (v (cdr pair)))
                (when (and v (not (my/lifeos-vui--empty-p v)))
                  (cond
                   ((string-equal k "DEADLINE") (org-deadline nil (my/lifeos-vui-normalize-date v)))
                   ((string-equal k "SCHEDULED") (org-schedule nil (my/lifeos-vui-normalize-date v)))
                   ((string-equal k "PRIORITY") (org-priority (string-to-char (upcase (format "%s" v)))))
                   (t (org-entry-put nil k (format "%s" v)))))))
            (save-buffer))))
      (when (fboundp 'my/lifeos-invalidate-project-analysis)
        (my/lifeos-invalidate-project-analysis))
      (run-hooks 'my/lifeos-vui-store-changed-hook)
      new-id)))

;;; Debounced Reactive Event Subscription Bus

(defun my/lifeos-vui-subscribe (callback)
  "Subscribe CALLBACK to all live LifeOS data sources.
Coalesces rapid bursts via `my/lifeos-vui-debounce-seconds'.
Returns a zero-argument cleanup closure suitable for `vui-use-effect'."
  (let* ((timer nil)
         (disposed nil)
         (trigger (lambda (&rest _)
                    (unless disposed
                      (if (<= my/lifeos-vui-debounce-seconds 0)
                          (funcall callback)
                        (when (timerp timer) (cancel-timer timer))
                        (setq timer
                              (run-with-timer
                               my/lifeos-vui-debounce-seconds nil
                               (lambda ()
                                 (setq timer nil)
                                 (unless disposed
                                   (funcall callback)))))))))
         (unsub-supertag (when (fboundp 'supertag-subscribe)
                           (ignore-errors
                             (supertag-subscribe :store-committed trigger)))))
    (add-hook 'my/lifeos-vui-store-changed-hook trigger)
    (add-hook 'my/lifeos-analysis-updated-hook trigger)
    (add-hook 'org-clock-in-hook trigger)
    (add-hook 'org-clock-out-hook trigger)
    (lambda ()
      (setq disposed t)
      (when (timerp timer) (cancel-timer timer))
      (when (functionp unsub-supertag)
        (ignore-errors (funcall unsub-supertag)))
      (remove-hook 'my/lifeos-vui-store-changed-hook trigger)
      (remove-hook 'my/lifeos-analysis-updated-hook trigger)
      (remove-hook 'org-clock-in-hook trigger)
      (remove-hook 'org-clock-out-hook trigger))))

(provide 'lifeos-vui-store)
;;; org/lifeos-vui-store.el ends here
