;; -*- lexical-binding: t -*-
;;; org/lifeos-recover.el --- Calm, responsive LifeOS Recover/Today surface

;;; Commentary:

;; Single operational entry surface for deciding what deserves attention now
;; without requiring vault cleanup or upfront check-in.  Combines authoritative
;; Org tasks, calendar commitments, active clock state, weekly intentions,
;; inbox findings, optional coordinator/solver evidence, and accepted/proposed
;; plan blocks behind a narrow plan-adapter boundary.
;;
;; Reuse contract (audited against existing modules):
;; - Reuses `lifeos-planning.el' graph analysis, intention ledger, and markers.
;; - Reuses `lifeos-agenda.el' `'org-marker' / `'org-hd-marker' conventions,
;;   calendar freshness check, and `embark-org' heading actions.
;; - Reuses `themes/fonts.el' default readable font; never shrinks type on
;;   narrow screens and wraps lines instead of hiding time constraints.
;; - Keeps overview and detail out of `window/popper.el'; only contextual help
;;   uses `with-help-window'.

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'org-clock)
(require 'seq)
(require 'subr-x)
(require 'lifeos-planning)
(require 'lifeos-forecast)
(require 'lifeos-schedule)
(require 'lifeos-solver)
(require 'lifeos-agenda)

;;; Customization & constants

(defcustom my/lifeos-recover-near-deadline-days 7
  "Initial horizon in local days for near-deadline prerequisites and decisions."
  :type 'integer
  :group 'my/lifeos)

(defcustom my/lifeos-recover-ready-alternatives-limit 5
  "Maximum number of fitting alternatives offered under `[Ready work]'."
  :type 'integer
  :group 'my/lifeos)

(defcustom my/lifeos-recover-detail-display-action
  '((display-buffer-reuse-window display-buffer-same-window))
  "Standard `display-buffer' action used for `*LifeOS Recover Detail*'.
By default, updates an already-visible detail window in place (such as one
opened with `my/lifeos-recover-toggle-detail' or a saved workspace layout),
and otherwise opens detail in the current window with `[Back]' restoring the
overview item and scroll position.  Users may customize this or add a rule to
`display-buffer-alist' instead of relying on automatic frame-width guessing."
  :type 'sexp
  :group 'my/lifeos)

(defcustom my/lifeos-recover-default-prep-minutes nil
  "Optional fallback preparation minutes before departure when not set on event.
When nil, missing prep time is reported explicitly as unknown."
  :type '(choice (const :tag "Unknown unless declared" nil) integer)
  :group 'my/lifeos)

(defcustom my/lifeos-recover-default-margin-minutes nil
  "Optional fallback departure margin minutes when not set on event.
When nil, missing departure margin is reported explicitly as unknown."
  :type '(choice (const :tag "Unknown unless declared" nil) integer)
  :group 'my/lifeos)

(defconst my/lifeos-recover-buffer-name "*LifeOS Recover*"
  "Name of the Recover overview buffer.")

(defconst my/lifeos-recover-detail-buffer-name "*LifeOS Recover Detail*"
  "Name of the Recover detail and secondary disclosure buffer.")

(defface my/lifeos-recover-section
  '((t :inherit org-agenda-structure :weight bold))
  "Face for section headings in Recover."
  :group 'my/lifeos)

(defface my/lifeos-recover-banner
  '((t :inherit bold))
  "Face for the next prep/leave transition banner."
  :group 'my/lifeos)

(defface my/lifeos-recover-urgent
  '((t :inherit warning :weight bold))
  "Face for imminent prep/leave or demonstrated risks."
  :group 'my/lifeos)

(defface my/lifeos-recover-good
  '((t :inherit success))
  "Face for current/verified evidence states."
  :group 'my/lifeos)

(defface my/lifeos-recover-error
  '((t :inherit error))
  "Face for infeasible or unavailable states."
  :group 'my/lifeos)

(defface my/lifeos-recover-muted
  '((t :inherit shadow))
  "Face for secondary explanations and provenance labels."
  :group 'my/lifeos)

;;; Core immutable data structures (Task 1.1)

(cl-defstruct (my/lifeos-recover-source-id
               (:constructor my/lifeos-recover-make-source-id))
  "Captured identity for an Org heading, calendar event, or synthetic item."
  id kind title marker file line fingerprint)

(cl-defstruct (my/lifeos-recover-evidence
               (:constructor my/lifeos-recover-make-evidence))
  "Provenance and freshness of planning evidence for one snapshot."
  state provenance request-id source-fingerprint calendar-status
  calendar-fresh-p solver-result solver-context feasibility-label
  unproved-reasons notes)

(cl-defstruct (my/lifeos-recover-override
               (:constructor my/lifeos-recover-make-override))
  "Date-scoped, ephemeral daily check-in and pre-draft session focus override.
Never persisted as durable Org policy or a second accepted schedule."
  date remaining-minutes remaining-windows work-mode protected-outcome
  deferred-ids focus-order updated-at)

(cl-defstruct (my/lifeos-recover-plan-block
               (:constructor my/lifeos-recover-make-plan-block))
  "Fixed, accepted, or proposed block inside the Recover day context."
  id kind authoritative-p source-id task-id project-id title
  start end minutes work-mode marker rationale protected-p)

(cl-defstruct (my/lifeos-recover-transition
               (:constructor my/lifeos-recover-make-transition))
  "Next timed transition worked backwards: appointment -> leave by -> start prep."
  appointment-title appointment-start appointment-end
  leave-by start-prep travel-minutes margin-minutes prep-minutes
  minutes-until-prep minutes-until-leave minutes-until-appointment
  due-now-p attendance checklist unknowns source-id)

(cl-defstruct (my/lifeos-recover-recommendation
               (:constructor my/lifeos-recover-make-recommendation))
  "Single explained `ONE MOVE' recommendation from the reconciled pipeline."
  tier kind title reason primary-action-label primary-action
  duration-minutes work-mode deadline provenance unproved-note
  switch-justification source-id item-data)

(cl-defstruct (my/lifeos-recover-decision
               (:constructor my/lifeos-recover-make-decision))
  "Bounded decision item categorized under Past due, Due soon, or Known risk."
  category title summary prompt deadline reason source-id item-data)

(cl-defstruct (my/lifeos-recover-alternative
               (:constructor my/lifeos-recover-make-alternative))
  "One fitting alternative shown on demand under `[Ready work]'."
  title duration-minutes work-mode deadline provenance fit-reason
  unproved-note source-id item-data)

(cl-defstruct (my/lifeos-recover-snapshot
               (:constructor my/lifeos-recover-make-snapshot))
  "Immutable snapshot backing one Recover render and its source actions."
  id sequence date now-minute captured-at source-fingerprint adapter-name
  stale-p stale-reason evidence override active-clock transition
  fixed-blocks accepted-blocks proposed-blocks tasks projects edges
  intentions inbox-items recommendation decisions has-known-deadlines-p
  alternatives remaining-usable-minutes availability-windows source-index)

;;; Plan adapter contract & discovery (Tasks 1.3, 1.4, 5.1, 5.2, 5.3)

(cl-defstruct (my/lifeos-plan-adapter
               (:constructor my/lifeos-make-plan-adapter))
  "Narrow integration boundary between Recover/Replan and plan storage."
  name available-fn read-blocks-fn build-scenario-fn accept-fn)

(defvar my/lifeos-plan-adapters nil
  "Registered plan adapters, searched in order for optional providers.")

(defvar my/lifeos-plan-adapter-override nil
  "When non-nil, force this `my/lifeos-plan-adapter' instance (for testing).")

(defvar my/lifeos-schedule-draft-provider nil
  "Optional schedule-draft provider plist for testing or custom integration.
Supported keys: `:parse-plan-fn', `:active-candidate-fn', `:accept-fn',
`:available-fn'.")

;;; Ephemeral runtime state & async guards (Tasks 1.5, 2.1)

(defvar my/lifeos-recover--daily-overrides (make-hash-table :test #'equal)
  "Ephemeral date-keyed `my/lifeos-recover-override' table (in-memory only).")

(defvar my/lifeos-recover--snapshot-sequence 0
  "Monotonically increasing counter for Recover snapshots.")

(defvar my/lifeos-recover--request-sequence 0
  "Monotonically increasing counter for asynchronous evidence requests.")

(defvar my/lifeos-recover--current-snapshot nil
  "Most recently built `my/lifeos-recover-snapshot'.")

(defvar my/lifeos-recover--pending-requests (make-hash-table :test #'equal)
  "Map from snapshot-id to latest accepted async request-id.")

(defvar my/lifeos-recover--now-function #'current-time
  "Clock source for Recover; override in tests for deterministic time.")

(defvar my/lifeos-recover--active-clock-function nil
  "Optional test hook returning active clock plist or nil.")

(defvar my/lifeos-recover--calendar-events-function nil
  "Optional test hook `(lambda (date) ...)' returning calendar event plists.")

(defvar my/lifeos-recover--inbox-function nil
  "Optional test hook returning incomplete inbox item plists.")

(defvar-local my/lifeos-recover--buffer-snapshot nil
  "Immutable snapshot bound to this Recover overview or detail buffer.")

(defvar-local my/lifeos-recover--return-state nil
  "Saved single-pane return state plist (`:item-id', `:point', `:window-start').")

(defvar-local my/lifeos-recover--detail-view nil
  "Current view kind rendered in the detail buffer.")

;;; Time helpers

(defun my/lifeos-recover--now ()
  "Return the current time via `my/lifeos-recover--now-function'."
  (funcall my/lifeos-recover--now-function))

(defun my/lifeos-recover--today-date (&optional time)
  "Return local YYYY-MM-DD date string for TIME (or now)."
  (format-time-string "%Y-%m-%d" (or time (my/lifeos-recover--now))))

(defun my/lifeos-recover--time-to-minute (time)
  "Convert Emacs TIME to epoch integer minute."
  (floor (/ (float-time time) 60)))

(defun my/lifeos-recover--minute-to-time (minute)
  "Convert epoch MINUTE to Emacs time."
  (seconds-to-time (* minute 60)))

(defun my/lifeos-recover--format-clock (minute)
  "Format epoch MINUTE as local HH:MM, or \"unknown\"."
  (if (numberp minute)
      (format-time-string "%H:%M" (my/lifeos-recover--minute-to-time minute))
    "unknown"))

(defun my/lifeos-recover--format-day-clock (minute)
  "Format epoch MINUTE as local \"Day HH:MM\", or \"unknown\"."
  (if (numberp minute)
      (format-time-string "%a %H:%M" (my/lifeos-recover--minute-to-time minute))
    "unknown"))

(defun my/lifeos-recover--day-bounds (date)
  "Return `(START-MINUTE . END-MINUTE)' for local DATE."
  (let ((start (my/lifeos-recover--time-to-minute
                (my/lifeos--date-time date "00:00")))
        (end (my/lifeos-recover--time-to-minute
              (my/lifeos--date-time (my/lifeos--date-add-days date 1) "00:00"))))
    (cons start end)))

(defun my/lifeos-recover--parse-deadline-minute (deadline)
  "Return epoch minute for Org DEADLINE string, or nil.
Timed deadlines preserve HH:MM; date-only deadlines use end of local day (23:59)."
  (when (and (stringp deadline)
             (string-match "\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)" deadline))
    (let ((date (match-string 1 deadline)))
      (if (string-match "\\([0-2][0-9]:[0-5][0-9]\\)" deadline)
          (my/lifeos-recover--time-to-minute
           (my/lifeos--date-time date (match-string 1 deadline)))
        (my/lifeos-recover--time-to-minute
         (my/lifeos--date-time date "23:59"))))))

(defun my/lifeos-recover--deadline-date-string (deadline)
  "Return YYYY-MM-DD portion of DEADLINE, or nil."
  (when (and (stringp deadline)
             (string-match "\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)" deadline))
    (match-string 1 deadline)))

(defun my/lifeos-recover--format-deadline-short (deadline)
  "Format Org DEADLINE concisely for display."
  (if-let* ((minute (my/lifeos-recover--parse-deadline-minute deadline)))
      (if (string-match-p "[0-2][0-9]:[0-5][0-9]" deadline)
          (format-time-string "%a %H:%M" (my/lifeos-recover--minute-to-time minute))
        (format-time-string "%a %b %d" (my/lifeos-recover--minute-to-time minute)))
    "no deadline"))

(defun my/lifeos-recover--parse-duration-minutes (value)
  "Parse integer or H:MM or Nm duration VALUE into minutes, or nil."
  (cond
   ((integerp value) (and (>= value 0) value))
   ((and (stringp value)
         (string-match "\\`[[:space:]]*\\([0-9]+\\):\\([0-5][0-9]\\)[[:space:]]*\\'" value))
    (+ (* 60 (string-to-number (match-string 1 value)))
       (string-to-number (match-string 2 value))))
   ((and (stringp value)
         (string-match "\\`[[:space:]]*\\([0-9]+\\)[[:space:]]*m?\\'" value))
    (string-to-number (match-string 1 value)))
   (t nil)))

;;; Date-scoped ephemeral overrides (Tasks 2.1, 2.2)

(defun my/lifeos-recover-get-override (&optional date)
  "Return active ephemeral override for local DATE (or today), or nil.
Overrides from prior dates automatically expire on local-day rollover."
  (let* ((target-date (or date (my/lifeos-recover--today-date)))
         (override (gethash target-date my/lifeos-recover--daily-overrides)))
    (when (and override
               (equal (my/lifeos-recover-override-date override) target-date))
      override)))

(cl-defun my/lifeos-recover-set-override
    (&key date remaining-minutes remaining-windows work-mode
          protected-outcome deferred-ids focus-order merge)
  "Record date-scoped ephemeral daily/session overrides in Emacs runtime state.
Never modifies Org files, recurring availability, weekly intentions, or task
metadata.  When MERGE is non-nil, preserve unset fields from the current day's
override.  Enforces at most one protected outcome."
  (let* ((target-date (or date (my/lifeos-recover--today-date)))
         (existing (and merge (my/lifeos-recover-get-override target-date))))
    (when (and work-mode
               (not (member work-mode my/lifeos-work-mode-values)))
      (user-error "Unsupported work mode: %s (expected %s)"
                  work-mode (string-join my/lifeos-work-mode-values ", ")))
    (when (and remaining-minutes
               (or (not (integerp remaining-minutes)) (< remaining-minutes 0)))
      (user-error "Remaining minutes must be a non-negative integer"))
    (when (and protected-outcome
               (not (and (listp protected-outcome)
                         (or (plist-get protected-outcome :id)
                             (plist-get protected-outcome :title)))))
      (user-error "Protected outcome must specify :id or :title"))
    (let ((override
           (my/lifeos-recover-make-override
            :date target-date
            :remaining-minutes (if (or remaining-minutes (not merge))
                                   remaining-minutes
                                 (and existing
                                      (my/lifeos-recover-override-remaining-minutes existing)))
            :remaining-windows (if (or remaining-windows (not merge))
                                   remaining-windows
                                 (and existing
                                      (my/lifeos-recover-override-remaining-windows existing)))
            :work-mode (if (or work-mode (not merge))
                           work-mode
                         (and existing (my/lifeos-recover-override-work-mode existing)))
            :protected-outcome (if (or protected-outcome (not merge))
                                   protected-outcome
                                 (and existing
                                      (my/lifeos-recover-override-protected-outcome existing)))
            :deferred-ids (if (or deferred-ids (not merge))
                              (delete-dups (copy-sequence deferred-ids))
                            (and existing
                                 (copy-sequence
                                  (my/lifeos-recover-override-deferred-ids existing))))
            :focus-order (if (or focus-order (not merge))
                             (delete-dups (copy-sequence focus-order))
                           (and existing
                                (copy-sequence
                                 (my/lifeos-recover-override-focus-order existing))))
            :updated-at (my/lifeos-recover--now))))
      (puthash target-date override my/lifeos-recover--daily-overrides)
      override)))

(defun my/lifeos-recover-reset-override (&optional date)
  "Clear date-scoped ephemeral overrides for DATE (or today)."
  (interactive)
  (let ((target-date (or date (my/lifeos-recover--today-date))))
    (remhash target-date my/lifeos-recover--daily-overrides)
    (when (called-interactively-p 'interactive)
      (message "Cleared today's ephemeral overrides (%s); weekly policy unchanged."
               target-date)
      (when (get-buffer my/lifeos-recover-buffer-name)
        (my/lifeos-recover-refresh)))))

(defun my/lifeos-recover-prune-expired-overrides (&optional date)
  "Remove ephemeral overrides not matching local DATE (or today)."
  (let ((target-date (or date (my/lifeos-recover--today-date)))
        expired)
    (maphash (lambda (key _val)
               (unless (equal key target-date)
                 (push key expired)))
             my/lifeos-recover--daily-overrides)
    (dolist (key expired)
      (remhash key my/lifeos-recover--daily-overrides))
    (length expired)))

;;; Source & input collectors (Task 1.2)

(defun my/lifeos-recover--active-clock ()
  "Return active Org clock plist, or nil."
  (if my/lifeos-recover--active-clock-function
      (funcall my/lifeos-recover--active-clock-function)
    (when (and (fboundp 'org-clock-is-active)
               (org-clock-is-active)
               (boundp 'org-clock-marker)
               (markerp org-clock-marker)
               (marker-buffer org-clock-marker))
      (with-current-buffer (marker-buffer org-clock-marker)
        (save-excursion
          (save-restriction
            (widen)
            (goto-char org-clock-marker)
            (org-back-to-heading t)
            (let* ((id (org-entry-get nil "ID"))
                   (title (my/lifeos--clean-supertag-title
                           (org-get-heading t t t t) "task"))
                   (state (org-get-todo-state))
                   (elapsed (if (fboundp 'org-clock-get-clocked-time)
                                (org-clock-get-clocked-time) 0))
                   (balance (my/lifeos-task-estimate-balance)))
              (list :id (or id (format "clock:%s:%d" (buffer-name) (point)))
                    :title title
                    :state state
                    :elapsed-minutes elapsed
                    :remaining-minutes (and (numberp balance) (> balance 0) balance)
                    :work-mode (org-entry-get nil "WORK_MODE")
                    :deadline (org-entry-get nil "DEADLINE")
                    :marker (copy-marker (point))))))))))

(defun my/lifeos-recover--extract-checklist-at-point ()
  "Extract checklist lines from current Org heading's body or PREP_CHECKLIST."
  (let (items)
    (when-let* ((prop (org-entry-get nil "PREP_CHECKLIST")))
      (dolist (part (split-string prop "[;,]" t "[[:space:]]+"))
        (push part items)))
    (when-let* ((bounds (my/lifeos--entry-section-bounds)))
      (save-excursion
        (goto-char (car bounds))
        (while (re-search-forward "^[[:space:]]*[-+*][[:space:]]+\\[[ X-]\\][[:space:]]+\\(.+\\)$"
                                  (cdr bounds) t)
          (push (string-trim (match-string-no-properties 1)) items))))
    (delete-dups (nreverse items))))

(defun my/lifeos-recover--calendar-events-for-date (date)
  "Return timed and busy calendar event plists overlapping local DATE."
  (if my/lifeos-recover--calendar-events-function
      (funcall my/lifeos-recover--calendar-events-function date)
    (let* ((file (expand-file-name "calendar.org" org-directory))
           (bounds (my/lifeos-recover--day-bounds date))
           (day-start (my/lifeos-recover--minute-to-time (car bounds)))
           (day-end (my/lifeos-recover--minute-to-time (cdr bounds)))
           events)
      (when (file-readable-p file)
        (with-current-buffer (find-file-noselect file)
          (org-with-wide-buffer
           (org-map-entries
            (lambda ()
              (when-let* ((range (my/lifeos--calendar-busy-range-at-point))
                          ((time-less-p (car range) day-end))
                          ((time-less-p day-start (cdr range))))
                (let* ((start-min (my/lifeos-recover--time-to-minute (car range)))
                       (end-min (my/lifeos-recover--time-to-minute (cdr range)))
                       (all-day-p (and (<= start-min (car bounds))
                                       (>= end-min (cdr bounds))))
                       (id (or (org-entry-get nil "entry-id")
                               (org-entry-get nil "ID")
                               (org-entry-get nil "event-id")
                               (format "cal:%s:%d" date start-min)))
                       (title (org-get-heading t t t t))
                       (attendance-raw (org-entry-get nil "ATTENDANCE"))
                       (attendance (and attendance-raw (downcase attendance-raw)))
                       (travel (my/lifeos-recover--parse-duration-minutes
                                (org-entry-get nil "TRAVEL_BEFORE")))
                       (margin (or (my/lifeos-recover--parse-duration-minutes
                                    (or (org-entry-get nil "DEPARTURE_MARGIN")
                                        (org-entry-get nil "TRAVEL_MARGIN")))
                                   my/lifeos-recover-default-margin-minutes))
                       (prep (or (my/lifeos-recover--parse-duration-minutes
                                  (or (org-entry-get nil "PREP_MINUTES")
                                      (org-entry-get nil "PREP_TIME")))
                                 my/lifeos-recover-default-prep-minutes))
                       (checklist (my/lifeos-recover--extract-checklist-at-point)))
                  (push (list :id id :title title :start start-min :end end-min
                              :all-day-p all-day-p :attendance attendance
                              :travel-minutes travel :margin-minutes margin
                              :prep-minutes prep :checklist checklist
                              :marker (copy-marker (point)))
                        events))))
            nil 'file))))
      (sort events (lambda (a b)
                     (< (plist-get a :start) (plist-get b :start)))))))

(defun my/lifeos-recover--inbox-items ()
  "Return incomplete items from `inbox.org'."
  (if my/lifeos-recover--inbox-function
      (funcall my/lifeos-recover--inbox-function)
    (let ((file (expand-file-name "inbox.org" org-directory))
          items)
      (when (file-readable-p file)
        (with-current-buffer (find-file-noselect file)
          (org-with-wide-buffer
           (org-map-entries
            (lambda ()
              (let ((state (org-get-todo-state))
                    (title (org-get-heading t t t t)))
                (unless (member state '("DONE" "CANCELLED"))
                  (push (list :id (or (org-entry-get nil "ID")
                                      (format "inbox:%d" (line-number-at-pos)))
                              :title (my/lifeos--clean-supertag-title title "task")
                              :state state
                              :marker (copy-marker (point))
                              :file file
                              :line (line-number-at-pos))
                        items))))
            nil 'file))))
      (nreverse items))))

(defun my/lifeos-recover--source-fingerprint (tasks projects calendar-events plan-fp)
  "Compute deterministic fingerprint across current snapshot inputs."
  (secure-hash
   'sha256
   (encode-coding-string
    (prin1-to-string
     (list :plan plan-fp
           :tasks (mapcar (lambda (r)
                            (list (plist-get r :id)
                                  (plist-get r :state)
                                  (plist-get r :minutes)
                                  (plist-get r :deadline)
                                  (plist-get r :work-mode)
                                  (plist-get r :scheduled)))
                          tasks)
           :projects (mapcar (lambda (p)
                               (list (plist-get p :id)
                                     (plist-get p :state)
                                     (plist-get p :deadline)
                                     (plist-get p :definition-status)))
                             projects)
           :calendar (mapcar (lambda (e)
                               (list (plist-get e :id)
                                     (plist-get e :start)
                                     (plist-get e :end)))
                             calendar-events)))
    'utf-8)))

(defun my/lifeos-recover--availability-for-day (date now-minute calendar-events fixed-blocks override)
  "Compute remaining usable availability windows for local DATE from NOW-MINUTE.
Respects OVERRIDE without modifying recurring availability in `planning.org'."
  (let* ((day-bounds (my/lifeos-recover--day-bounds date))
         (day-end (cdr day-bounds))
         (raw-windows
          (cond
           ((and override (my/lifeos-recover-override-remaining-windows override))
            (copy-tree (my/lifeos-recover-override-remaining-windows override)))
           (t
            (let* ((week-start (my/lifeos--date-add-days
                                date (- (let ((w (string-to-number
                                                  (format-time-string
                                                   "%w" (my/lifeos--date-time date "00:00")))))
                                          (if (zerop w) 6 (1- w))))))
                   (week-windows (condition-case nil
                                     (my/lifeos--availability-for-week week-start)
                                   (error nil)))
                   today-wins)
              (dolist (win week-windows)
                (let ((ws (my/lifeos-recover--time-to-minute (plist-get win :start)))
                      (we (my/lifeos-recover--time-to-minute (plist-get win :end))))
                  (when (and (< ws day-end) (> we now-minute))
                    (push (list :start (max ws now-minute)
                                :end (min we day-end)
                                :modes (plist-get win :modes))
                          today-wins))))
              (or (nreverse today-wins)
                  ;; Conservative default working remainder when no planning.org table exists
                  (when (< now-minute day-end)
                    (list (list :start now-minute
                                :end (min day-end
                                          (my/lifeos-recover--time-to-minute
                                           (my/lifeos--date-time date "18:00")))
                                :modes my/lifeos-work-mode-values))))))))
         (busy nil)
         (windows nil))
    ;; Remove invalid/empty windows
    (setq raw-windows
          (seq-filter (lambda (w) (< (plist-get w :start) (plist-get w :end)))
                      raw-windows))
    ;; Collect busy intervals from calendar and fixed blocks
    (dolist (ev calendar-events)
      (when (and (numberp (plist-get ev :start)) (numberp (plist-get ev :end)))
        (let* ((travel (or (plist-get ev :travel-minutes) 0))
               (margin (or (plist-get ev :margin-minutes) 0))
               (prep (or (plist-get ev :prep-minutes) 0))
               (busy-start (- (plist-get ev :start) travel margin prep)))
          (push (cons busy-start (plist-get ev :end)) busy))))
    (dolist (blk fixed-blocks)
      (when (and (numberp (my/lifeos-recover-plan-block-start blk))
                 (numberp (my/lifeos-recover-plan-block-end blk)))
        (push (cons (my/lifeos-recover-plan-block-start blk)
                    (my/lifeos-recover-plan-block-end blk))
              busy)))
    ;; Subtract busy intervals in epoch minutes
    (setq windows raw-windows)
    (dolist (b busy)
      (let (next)
        (dolist (w windows)
          (let ((ws (plist-get w :start)) (we (plist-get w :end))
                (bs (car b)) (be (cdr b)))
            (if (or (<= we bs) (<= be ws))
                (push w next)
              (when (< ws bs)
                (push (list :start ws :end bs :modes (plist-get w :modes)) next))
              (when (< be we)
                (push (list :start be :end we :modes (plist-get w :modes)) next)))))
        (setq windows (sort next (lambda (a b) (< (plist-get a :start)
                                                  (plist-get b :start)))))))
    (let* ((total-from-windows
            (seq-reduce (lambda (acc w)
                          (+ acc (max 0 (- (plist-get w :end) (plist-get w :start)))))
                        windows 0))
           (override-cap (and override
                              (my/lifeos-recover-override-remaining-minutes override)))
           (usable (if (numberp override-cap)
                       (if (> total-from-windows 0)
                           (min override-cap total-from-windows)
                         override-cap)
                     total-from-windows)))
      (list :windows windows :usable-minutes usable))))

;;; Prep/leave transition calculator (Task 2.6)

(defun my/lifeos-recover--compute-transition (now-minute calendar-events calendar-status)
  "Compute next timed transition (appointment -> leave by -> start prep).
Marks missing travel, margin, prep, attendance, or calendar freshness explicitly
as unknown."
  (let* ((upcoming
          (seq-filter
           (lambda (ev)
             (and (not (plist-get ev :all-day-p))
                  (numberp (plist-get ev :start))
                  (> (plist-get ev :start) now-minute)))
           calendar-events))
         (next-ev (car (sort (copy-sequence upcoming)
                             (lambda (a b)
                               (< (plist-get a :start) (plist-get b :start))))))
         (cal-fresh-p (equal calendar-status "CURRENT")))
    (when next-ev
      (let* ((appt-start (plist-get next-ev :start))
             (appt-end (plist-get next-ev :end))
             (attendance (plist-get next-ev :attendance))
             (travel (plist-get next-ev :travel-minutes))
             (margin (plist-get next-ev :margin-minutes))
             (prep (plist-get next-ev :prep-minutes))
             (unknowns nil)
             leave-by start-prep)
        (unless cal-fresh-p
          (push (format "Calendar freshness is %s; appointment time may be stale."
                        (or calendar-status "UNKNOWN"))
                unknowns))
        (cond
         ((equal attendance "remote")
          (let ((setup (or travel 0)))
            (setq leave-by (- appt-start setup (or margin 0)))
            (if (numberp prep)
                (setq start-prep (- leave-by prep))
              (push "Prep allowance not declared (start prep unknown)." unknowns))))
         (t
          (unless attendance
            (push "Attendance mode (in-person/remote) unknown." unknowns))
          (if (numberp travel)
              (progn
                (unless (numberp margin)
                  (push "Departure margin not declared; using 0m margin." unknowns))
                (setq leave-by (- appt-start travel (or margin 0)))
                (if (numberp prep)
                    (setq start-prep (- leave-by prep))
                  (push "Prep allowance not declared (start prep unknown)." unknowns)))
            (push "Travel time unknown (leave-by and start-prep cannot be proven)." unknowns)
            (when (numberp prep)
              (setq start-prep (- appt-start prep))
              (push "Start-prep shown without travel allowance." unknowns)))))
        (let* ((until-appt (- appt-start now-minute))
               (until-leave (and leave-by (- leave-by now-minute)))
               (until-prep (and start-prep (- start-prep now-minute)))
               (due-now-p (or (and until-prep (<= until-prep 0))
                              (and until-leave (<= until-leave 0))))
               (source-id (my/lifeos-recover-make-source-id
                           :id (plist-get next-ev :id)
                           :kind 'calendar
                           :title (plist-get next-ev :title)
                           :marker (plist-get next-ev :marker))))
          (my/lifeos-recover-make-transition
           :appointment-title (plist-get next-ev :title)
           :appointment-start appt-start
           :appointment-end appt-end
           :leave-by leave-by
           :start-prep start-prep
           :travel-minutes travel
           :margin-minutes margin
           :prep-minutes prep
           :minutes-until-prep until-prep
           :minutes-until-leave until-leave
           :minutes-until-appointment until-appt
           :due-now-p due-now-p
           :attendance (or attendance "unknown")
           :checklist (plist-get next-ev :checklist)
           :unknowns (nreverse unknowns)
           :source-id source-id))))))

;;; Plan adapters: built-in & optional schedule-draft (Tasks 1.3, 1.4, 5.1-5.4)

(defun my/lifeos-recover--fixed-blocks-from-inputs (date tasks calendar-events)
  "Build fixed `my/lifeos-recover-plan-block' list for DATE from CALENDAR-EVENTS and TASKS."
  (let* ((bounds (my/lifeos-recover--day-bounds date))
         (day-start (car bounds))
         (day-end (cdr bounds))
         blocks)
    (dolist (ev calendar-events)
      (when (and (numberp (plist-get ev :start)) (numberp (plist-get ev :end)))
        (push (my/lifeos-recover-make-plan-block
               :id (format "fixed-cal:%s" (plist-get ev :id))
               :kind 'calendar
               :authoritative-p t
               :source-id (plist-get ev :id)
               :title (plist-get ev :title)
               :start (plist-get ev :start)
               :end (plist-get ev :end)
               :minutes (max 0 (- (plist-get ev :end) (plist-get ev :start)))
               :marker (plist-get ev :marker)
               :protected-p t
               :rationale "Fixed calendar commitment")
              blocks)))
    (dolist (task tasks)
      (when (and (member (plist-get task :state) '("TODO" "NEXT"))
                 (plist-get task :scheduled))
        (let* ((sched (plist-get task :scheduled))
               (start (if (numberp sched) sched
                        (my/lifeos-recover--time-to-minute sched)))
               (mins (or (plist-get task :minutes) 30))
               (end (+ start mins)))
          (when (and (< start day-end) (> end day-start))
            (push (my/lifeos-recover-make-plan-block
                   :id (format "fixed-task:%s" (plist-get task :id))
                   :kind 'fixed
                   :authoritative-p t
                   :source-id (plist-get task :id)
                   :task-id (plist-get task :id)
                   :project-id (plist-get task :project-id)
                   :title (plist-get task :title)
                   :start start :end end :minutes mins
                   :work-mode (plist-get task :work-mode)
                   :marker (plist-get task :marker)
                   :protected-p t
                   :rationale "Fixed timed SCHEDULED task")
                  blocks)))))
    (sort blocks (lambda (a b)
                   (< (my/lifeos-recover-plan-block-start a)
                      (my/lifeos-recover-plan-block-start b))))))

(defun my/lifeos-plan-builtin--read-blocks (date _now-minute context)
  "Built-in adapter block reader: derives fixed blocks without inventing accepted plans."
  (let* ((tasks (plist-get context :tasks))
         (calendar-events (plist-get context :calendar-events))
         (fixed (my/lifeos-recover--fixed-blocks-from-inputs date tasks calendar-events)))
    (list :fixed fixed
          :accepted nil
          :proposed nil
          :plan-fingerprint "builtin-ephemeral"
          :valid-p t
          :issues nil)))

(defun my/lifeos-plan-builtin--build-scenario (snapshot disruption protections)
  "Built-in adapter scenario builder starting at SNAPSHOT's current minute."
  (list :adapter 'builtin
        :date (my/lifeos-recover-snapshot-date snapshot)
        :horizon-start (my/lifeos-recover-snapshot-now-minute snapshot)
        :snapshot-id (my/lifeos-recover-snapshot-id snapshot)
        :source-fingerprint (my/lifeos-recover-snapshot-source-fingerprint snapshot)
        :disruption disruption
        :protections protections
        :fixed-blocks (my/lifeos-recover-snapshot-fixed-blocks snapshot)
        :accepted-blocks nil
        :discarded-proposals nil))

(defun my/lifeos-plan-builtin--accept (snapshot preview &optional _allow-risk)
  "Built-in adapter acceptance: stores ONLY ephemeral session focus overrides.
Never writes Org files, never creates a second accepted schedule, and never
synthesizes Org SCHEDULED timestamps."
  (let* ((date (my/lifeos-recover-snapshot-date snapshot))
         (disruption (plist-get preview :disruption))
         (protections (plist-get preview :protections))
         (consequences (plist-get preview :consequences))
         (deferred-ids
          (delq nil
                (mapcar (lambda (item) (plist-get item :source-id))
                        (append (plist-get consequences :deferred)
                                (plist-get consequences :no-longer-fits)))))
         (focus-order
          (delq nil
                (mapcar (lambda (item) (plist-get item :source-id))
                        (append (plist-get consequences :stayed)
                                (plist-get consequences :moved)))))
         (existing (my/lifeos-recover-get-override date))
         (remaining (or (plist-get disruption :remaining-minutes)
                        (and existing
                             (my/lifeos-recover-override-remaining-minutes existing))))
         (work-mode (or (plist-get disruption :work-mode)
                        (and existing
                             (my/lifeos-recover-override-work-mode existing))))
         (protected-outcome (or (plist-get protections :protected-outcome)
                                (and existing
                                     (my/lifeos-recover-override-protected-outcome existing))))
         (override (my/lifeos-recover-set-override
                    :date date
                    :remaining-minutes remaining
                    :work-mode work-mode
                    :protected-outcome protected-outcome
                    :deferred-ids deferred-ids
                    :focus-order focus-order)))
    (list :accepted-p t
          :mode 'ephemeral-session-override
          :authoritative-plan-written-p nil
          :override override
          :message "Applied as ephemeral session focus overrides for today (not an accepted Org schedule).")))

(defconst my/lifeos-plan-builtin-adapter
  (my/lifeos-make-plan-adapter
   :name 'builtin
   :available-fn (lambda () t)
   :read-blocks-fn #'my/lifeos-plan-builtin--read-blocks
   :build-scenario-fn #'my/lifeos-plan-builtin--build-scenario
   :accept-fn #'my/lifeos-plan-builtin--accept)
  "Built-in plan adapter operating without adjustable schedule drafts.")

(defun my/lifeos-plan-schedule-draft--available-p ()
  "Return non-nil when adjustable schedule-draft capability is installed."
  (if my/lifeos-schedule-draft-provider
      (let ((fn (plist-get my/lifeos-schedule-draft-provider :available-fn)))
        (if fn (funcall fn) t))
    (and (featurep 'lifeos-schedule)
         (fboundp 'my/lifeos-schedule-parse-current-plan)
         (fboundp 'my/lifeos-schedule-accept))))

(defun my/lifeos-plan-schedule-draft--read-blocks (date _now-minute context)
  "Read fixed, accepted, and visibly non-authoritative proposed blocks."
  (let* ((tasks (plist-get context :tasks))
         (calendar-events (plist-get context :calendar-events))
         (fixed (my/lifeos-recover--fixed-blocks-from-inputs date tasks calendar-events))
         (bounds (my/lifeos-recover--day-bounds date))
         (day-start (car bounds))
         (day-end (cdr bounds))
         (parse-fn (or (plist-get my/lifeos-schedule-draft-provider :parse-plan-fn)
                       #'my/lifeos-schedule-parse-current-plan))
         (parsed (condition-case err
                     (funcall parse-fn)
                   (error (list :present-p nil :valid-p nil
                                :issues (list (error-message-string err))))))
         (cand-fn (plist-get my/lifeos-schedule-draft-provider :active-candidate-fn))
         (active-candidate (if cand-fn (funcall cand-fn)
                             (bound-and-true-p my/lifeos-schedule-active-candidate)))
         accepted proposed)
    (when (and (plist-get parsed :valid-p) (plist-get parsed :blocks))
      (dolist (blk (plist-get parsed :blocks))
        (let ((start (plist-get blk :start))
              (end (plist-get blk :end)))
          (when (and (numberp start) (numberp end)
                     (< start day-end) (> end day-start))
            (push (my/lifeos-recover-make-plan-block
                   :id (or (plist-get blk :id)
                           (format "accepted:%s:%d" (plist-get blk :source-id) start))
                   :kind 'accepted
                   :authoritative-p t
                   :source-id (plist-get blk :source-id)
                   :task-id (plist-get blk :task-id)
                   :project-id (plist-get blk :project-id)
                   :title (plist-get blk :title)
                   :start start :end end
                   :minutes (or (plist-get blk :minutes) (- end start))
                   :marker (plist-get blk :marker)
                   :rationale "Accepted schedule block")
                  accepted)))))
    ;; Proposed draft blocks are visibly non-authoritative
    (let ((raw-proposed
           (cond
            ((and active-candidate (my/lifeos-schedule-candidate-p active-candidate))
             (my/lifeos-schedule-candidate-blocks active-candidate))
            ((and (listp active-candidate) (plist-get active-candidate :blocks))
             (plist-get active-candidate :blocks))
            (t nil))))
      (dolist (blk raw-proposed)
        (let ((start (plist-get blk :start))
              (end (plist-get blk :end)))
          (when (and (numberp start) (numberp end)
                     (< start day-end) (> end day-start))
            (push (my/lifeos-recover-make-plan-block
                   :id (or (plist-get blk :id)
                           (format "proposed:%s:%d" (plist-get blk :source-id) start))
                   :kind 'proposed
                   :authoritative-p nil
                   :source-id (plist-get blk :source-id)
                   :task-id (plist-get blk :task-id)
                   :project-id (plist-get blk :project-id)
                   :title (plist-get blk :title)
                   :start start :end end
                   :minutes (or (plist-get blk :minutes) (- end start))
                   :marker (plist-get blk :marker)
                   :rationale "Unaccepted schedule-draft proposal")
                  proposed)))))
    (list :fixed fixed
          :accepted (sort accepted (lambda (a b)
                                     (< (my/lifeos-recover-plan-block-start a)
                                        (my/lifeos-recover-plan-block-start b))))
          :proposed (sort proposed (lambda (a b)
                                     (< (my/lifeos-recover-plan-block-start a)
                                        (my/lifeos-recover-plan-block-start b))))
          :plan-fingerprint (or (plist-get parsed :fingerprint) "")
          :valid-p (plist-get parsed :valid-p)
          :issues (plist-get parsed :issues))))

(defun my/lifeos-plan-schedule-draft--build-scenario (snapshot disruption protections)
  "Build schedule-draft recovery scenario preserving protected accepted blocks
and discarding obsolete unprotected future proposals."
  (let* ((now-min (my/lifeos-recover-snapshot-now-minute snapshot))
         (protected-ids (plist-get protections :protected-block-ids))
         (accepted (my/lifeos-recover-snapshot-accepted-blocks snapshot))
         (proposed (my/lifeos-recover-snapshot-proposed-blocks snapshot))
         (discarded (seq-filter
                     (lambda (blk)
                       (and (>= (my/lifeos-recover-plan-block-start blk) now-min)
                            (not (member (my/lifeos-recover-plan-block-id blk)
                                         protected-ids))))
                     proposed)))
    (list :adapter 'schedule-draft
          :date (my/lifeos-recover-snapshot-date snapshot)
          :horizon-start now-min
          :snapshot-id (my/lifeos-recover-snapshot-id snapshot)
          :source-fingerprint (my/lifeos-recover-snapshot-source-fingerprint snapshot)
          :disruption disruption
          :protections protections
          :fixed-blocks (my/lifeos-recover-snapshot-fixed-blocks snapshot)
          :accepted-blocks accepted
          :discarded-proposals discarded)))

(defun my/lifeos-plan-schedule-draft--accept (snapshot preview &optional allow-risk)
  "Delegate reviewed recovery acceptance to the schedule-draft guarded transaction."
  (let ((provider-accept (plist-get my/lifeos-schedule-draft-provider :accept-fn)))
    (cond
     (provider-accept
      (let ((res (funcall provider-accept snapshot preview allow-risk)))
        (append (list :accepted-p t
                      :mode 'schedule-draft-guarded-transaction
                      :authoritative-plan-written-p t)
                (if (listp res) res (list :plan-result res)))))
     ((and (bound-and-true-p my/lifeos-schedule-active-candidate)
           (fboundp 'my/lifeos-schedule-accept))
      (let ((res (my/lifeos-schedule-accept
                  my/lifeos-schedule-active-candidate allow-risk)))
        (list :accepted-p t
              :mode 'schedule-draft-guarded-transaction
              :authoritative-plan-written-p t
              :plan-result res
              :message "Accepted through schedule-draft guarded transaction.")))
     (t
      ;; If schedule-draft module is loaded but no candidate is open for today,
      ;; apply session focus overrides cleanly without writing synthetic Org timestamps.
      (let ((fallback (my/lifeos-plan-builtin--accept snapshot preview allow-risk)))
        (plist-put fallback :message
                   "No open schedule-draft candidate; applied as ephemeral session focus overrides (Org accepted schedule unchanged)."))))))

(defconst my/lifeos-plan-schedule-draft-adapter
  (my/lifeos-make-plan-adapter
   :name 'schedule-draft
   :available-fn #'my/lifeos-plan-schedule-draft--available-p
   :read-blocks-fn #'my/lifeos-plan-schedule-draft--read-blocks
   :build-scenario-fn #'my/lifeos-plan-schedule-draft--build-scenario
   :accept-fn #'my/lifeos-plan-schedule-draft--accept)
  "Optional plan adapter integrating with adjustable schedule drafts.")

(setq my/lifeos-plan-adapters
      (list my/lifeos-plan-schedule-draft-adapter
            my/lifeos-plan-builtin-adapter))

(defun my/lifeos-plan-active-adapter ()
  "Return the active `my/lifeos-plan-adapter'.
Selects the first available registered adapter, falling back to built-in."
  (or my/lifeos-plan-adapter-override
      (seq-find (lambda (adapter)
                  (funcall (my/lifeos-plan-adapter-available-fn adapter)))
                my/lifeos-plan-adapters)
      my/lifeos-plan-builtin-adapter))

;;; Evidence classification (Task 3.3)

(defun my/lifeos-recover--classify-evidence (analysis solver-result solver-context
                                                     calendar-status source-fingerprint)
  "Return `my/lifeos-recover-evidence' for current inputs."
  (let* ((running-p (and (boundp 'my/lifeos-solver-process)
                         (processp my/lifeos-solver-process)
                         (process-live-p my/lifeos-solver-process)))
         (request-id (and solver-context
                          (alist-get 'requestId (plist-get solver-context :request))))
         (result-id (and solver-result (alist-get 'requestId solver-result)))
         (stale-p (or (bound-and-true-p my/lifeos-project-analysis-stale)
                      (and solver-result request-id result-id
                           (not (equal request-id result-id)))))
         (state
          (cond
           ((null analysis) 'unavailable)
           (running-p 'running)
           ((null solver-result) 'local-only)
           (stale-p 'stale)
           (t 'current)))
         (provenance
          (if (eq state 'current) 'coordinator-solver 'local-heuristic))
         (portfolio (and solver-result (alist-get 'baselinePortfolio solver-result)))
         (feasibility (or (and (eq state 'current) portfolio
                               (alist-get 'feasibility portfolio))
                          (and (eq state 'current) solver-result
                               (alist-get 'feasibility (alist-get 'baseline solver-result)))
                          "UNPROVED"))
         (unproved nil))
    (unless (eq state 'current)
      (push (pcase state
              ('running "Coordinator/solver check is still running.")
              ('stale "Coordinator/solver evidence is stale; local heuristics used.")
              ('local-only "Coordinator/solver unavailable; local heuristics only.")
              ('unavailable "Planning analysis is unavailable."))
            unproved))
    (unless (equal calendar-status "CURRENT")
      (push (format "Calendar freshness is %s." (or calendar-status "UNKNOWN"))
            unproved))
    (my/lifeos-recover-make-evidence
     :state state
     :provenance provenance
     :request-id (or request-id result-id)
     :source-fingerprint source-fingerprint
     :calendar-status (or calendar-status "UNKNOWN")
     :calendar-fresh-p (equal calendar-status "CURRENT")
     :solver-result solver-result
     :solver-context solver-context
     :feasibility-label feasibility
     :unproved-reasons (nreverse unproved))))

(defun my/lifeos-recover--evidence-badge (evidence)
  "Return human-readable uppercase badge for EVIDENCE state."
  (pcase (my/lifeos-recover-evidence-state evidence)
    ('current "CURRENT")
    ('stale "STALE")
    ('local-only "LOCAL ONLY")
    ('running "RUNNING")
    ('unavailable "UNAVAILABLE")
    (_ "UNAVAILABLE")))

;;; Reconciled 6-step recommendation pipeline & DECISIONS (Tasks 2.3, 2.4, 2.5)

(defun my/lifeos-recover--task-actionable-p (task edges)
  "Return non-nil when TASK is an eligible, executable, unblocked active leaf."
  (and (plist-get task :eligible)
       (plist-get task :executable)
       (member (plist-get task :state) '("TODO" "NEXT"))
       (null (alist-get (plist-get task :id) edges nil nil #'equal))))

(defun my/lifeos-recover--task-bare-overdue-p (task date)
  "Return non-nil when TASK has a deadline strictly before local DATE."
  (when-let* ((d-date (my/lifeos-recover--deadline-date-string
                       (plist-get task :deadline))))
    (string< d-date date)))

(defun my/lifeos-recover--task-near-deadline-p (task date now-minute)
  "Return non-nil when TASK has a non-overdue deadline within the near horizon."
  (when-let* ((d-min (my/lifeos-recover--parse-deadline-minute
                      (plist-get task :deadline)))
              (d-date (my/lifeos-recover--deadline-date-string
                       (plist-get task :deadline))))
    (let ((horizon-end (+ now-minute (* my/lifeos-recover-near-deadline-days 24 60))))
      (and (not (string< d-date date))
           (<= d-min horizon-end)))))

(defun my/lifeos-recover--task-matches-protected-p (task override)
  "Return non-nil when TASK advances OVERRIDE's protected outcome."
  (when-let* ((po (and override
                       (my/lifeos-recover-override-protected-outcome override))))
    (let ((po-id (plist-get po :id))
          (po-title (plist-get po :title)))
      (or (and po-id (equal (plist-get task :id) po-id))
          (and po-id (equal (plist-get task :project-id) po-id))
          (and po-title (equal (plist-get task :title) po-title))
          (and po-title (equal (plist-get task :project-title) po-title))))))

(defun my/lifeos-recover--task-fits-time-p (task usable-minutes transition)
  "Return non-nil when TASK has a known positive duration fitting current capacity."
  (let* ((mins (plist-get task :minutes))
         (until-prep (and transition
                          (or (my/lifeos-recover-transition-minutes-until-prep transition)
                              (my/lifeos-recover-transition-minutes-until-leave transition)
                              (my/lifeos-recover-transition-minutes-until-appointment transition))))
         (window-cap (cond
                      ((and (numberp usable-minutes) (numberp until-prep) (> until-prep 0))
                       (min usable-minutes until-prep))
                      ((numberp usable-minutes) usable-minutes)
                      ((and (numberp until-prep) (> until-prep 0)) until-prep)
                      (t nil))))
    (and (numberp mins) (> mins 0)
         (or (null window-cap) (<= mins window-cap)))))

(defun my/lifeos-recover--task-intention-deficit (task intentions)
  "Return maximum positive target-remaining deficit among INTENTIONS matching TASK."
  (let ((best 0))
    (dolist (row intentions best)
      (let ((rem (plist-get row :target-remaining))
            (sel (plist-get row :selector)))
        (when (and (numberp rem) (> rem best))
          (let ((parsed (and (stringp sel)
                             (condition-case nil
                                 (my/lifeos-read-selector sel)
                               (error nil)))))
            (when (or (and parsed
                           (condition-case nil
                               (my/lifeos-selector-match-p parsed task)
                             (error nil)))
                      (and (plist-get row :matching-ids)
                           (member (plist-get task :id)
                                   (plist-get row :matching-ids))))
              (setq best rem))))))))

(defun my/lifeos-recover--tie-break< (left-deadline left-id right-deadline right-id)
  "Break ties by earliest affected deadline (minute or nil), then stable ID."
  (let ((ld (or left-deadline most-positive-fixnum))
        (rd (or right-deadline most-positive-fixnum)))
    (if (/= ld rd)
        (< ld rd)
      (string< (or left-id "") (or right-id "")))))

(defun my/lifeos-recover--reachable-prereq-chains (target-id edges by-id &optional visited)
  "Return list of chains `(PREREQ ... TARGET)' from actionable prerequisites to TARGET-ID."
  (unless (member target-id visited)
    (let ((direct (alist-get target-id edges nil nil #'equal))
          chains)
      (dolist (dep-id direct)
        (when-let* ((dep (gethash dep-id by-id)))
          (if (my/lifeos-recover--task-actionable-p dep edges)
              (push (list dep-id target-id) chains)
            (dolist (sub (my/lifeos-recover--reachable-prereq-chains
                          dep-id edges by-id (cons target-id visited)))
              (push (append sub (list target-id)) chains)))))
      (nreverse chains))))

(defun my/lifeos-recover--find-deadline-repairs (tasks evidence edges by-id override)
  "Step 4a: find demonstrated deadline violations with an actionable repair."
  (let ((deferred (and override (my/lifeos-recover-override-deferred-ids override)))
        (solver-res (and (eq (my/lifeos-recover-evidence-state evidence) 'current)
                         (my/lifeos-recover-evidence-solver-result evidence)))
        (candidates nil))
    ;; Explicit solver conflicts with actionable repair task
    (when solver-res
      (dolist (conflict (alist-get 'conflicts (alist-get 'baseline solver-res)))
        (let* ((repair-id (alist-get 'repairTaskId conflict))
               (task (and repair-id (gethash repair-id by-id))))
          (when (and task
                     (not (member repair-id deferred))
                     (my/lifeos-recover--task-actionable-p task edges))
            (push (list :task task
                        :deadline-min (my/lifeos-recover--parse-deadline-minute
                                       (or (alist-get 'deadline conflict)
                                           (plist-get task :deadline)))
                        :reason (or (alist-get 'message conflict)
                                    "Demonstrated deadline violation with actionable repair.")
                        :provenance 'coordinator-solver)
                  candidates)))))
    ;; Task-annotated verified deadline violation repairs (e.g. from coordinator evidence)
    (dolist (task tasks)
      (when (and (plist-get task :deadline-violation-repair)
                 (not (member (plist-get task :id) deferred))
                 (my/lifeos-recover--task-actionable-p task edges))
        (push (list :task task
                    :deadline-min (my/lifeos-recover--parse-deadline-minute
                                   (plist-get task :deadline))
                    :reason (if (stringp (plist-get task :deadline-violation-repair))
                                (plist-get task :deadline-violation-repair)
                              "Demonstrated deadline violation with actionable repair.")
                    :provenance (my/lifeos-recover-evidence-provenance evidence))
              candidates)))
    (sort candidates
          (lambda (a b)
            (my/lifeos-recover--tie-break<
             (plist-get a :deadline-min) (plist-get (plist-get a :task) :id)
             (plist-get b :deadline-min) (plist-get (plist-get b :task) :id))))))

(defun my/lifeos-recover--find-near-prerequisites (tasks edges by-id date now-minute override)
  "Step 4b: find actionable prerequisites for near (<=7d) deadlines using verified EDGES."
  (let ((deferred (and override (my/lifeos-recover-override-deferred-ids override)))
        candidates)
    (dolist (target tasks)
      (when (and (member (plist-get target :state) '("TODO" "NEXT" "WAITING"))
                 (my/lifeos-recover--task-near-deadline-p target date now-minute))
        (let ((target-dmin (my/lifeos-recover--parse-deadline-minute
                            (plist-get target :deadline))))
          (dolist (chain (my/lifeos-recover--reachable-prereq-chains
                          (plist-get target :id) edges by-id))
            (let* ((prereq-id (car chain))
                   (prereq (gethash prereq-id by-id)))
              (when (and prereq
                         (not (member prereq-id deferred))
                         (my/lifeos-recover--task-actionable-p prereq edges))
                (push (list :task prereq
                            :target target
                            :chain chain
                            :chain-titles (mapcar (lambda (cid)
                                                    (or (plist-get (gethash cid by-id) :title)
                                                        cid))
                                                  chain)
                            :deadline-min target-dmin)
                      candidates)))))))
    (sort candidates
          (lambda (a b)
            (my/lifeos-recover--tie-break<
             (plist-get a :deadline-min) (plist-get (plist-get a :task) :id)
             (plist-get b :deadline-min) (plist-get (plist-get b :task) :id))))))

(defun my/lifeos-recover--solver-placements-for-day (evidence date now-minute)
  "Return solver placements from CURRENT EVIDENCE overlapping remainder of DATE."
  (when (eq (my/lifeos-recover-evidence-state evidence) 'current)
    (let* ((res (my/lifeos-recover-evidence-solver-result evidence))
           (placements (alist-get 'placements (alist-get 'baseline res)))
           (day-end (cdr (my/lifeos-recover--day-bounds date))))
      (sort
       (seq-filter
        (lambda (p)
          (let ((start (alist-get 'start p))
                (end (alist-get 'end p)))
            (and (numberp start) (numberp end)
                 (< start day-end) (> end now-minute))))
        (append placements nil))
       (lambda (a b)
         (< (alist-get 'start a) (alist-get 'start b)))))))

(defun my/lifeos-recover--rank-ready-tasks (tasks edges date now-minute usable-minutes
                                                  transition override intentions)
  "Deterministically rank fitting, ready, non-bare-overdue TASKS for Step 5b and `[Ready work]'."
  (let* ((deferred (and override (my/lifeos-recover-override-deferred-ids override)))
         (focus-order (and override (my/lifeos-recover-override-focus-order override)))
         (pref-mode (and override (my/lifeos-recover-override-work-mode override)))
         (priority-rank '(("A" . 0) ("B" . 1) ("C" . 2) ("D" . 3)))
         (impact-rank '(("High" . 0) ("Medium" . 1) ("Low" . 2)))
         (fitting
          (seq-filter
           (lambda (task)
             (and (my/lifeos-recover--task-actionable-p task edges)
                  (not (member (plist-get task :id) deferred))
                  (not (my/lifeos-recover--task-bare-overdue-p task date))
                  (my/lifeos-recover--task-fits-time-p task usable-minutes transition)))
           tasks)))
    (sort
     (copy-sequence fitting)
     (lambda (a b)
       (let* ((a-prot (if (my/lifeos-recover--task-matches-protected-p a override) 0 1))
              (b-prot (if (my/lifeos-recover--task-matches-protected-p b override) 0 1))
              (a-foc (or (cl-position (plist-get a :id) focus-order :test #'equal) 9999))
              (b-foc (or (cl-position (plist-get b :id) focus-order :test #'equal) 9999))
              (a-mode (if (and pref-mode (equal (plist-get a :work-mode) pref-mode)) 0 1))
              (b-mode (if (and pref-mode (equal (plist-get b :work-mode) pref-mode)) 0 1))
              (a-dmin (or (my/lifeos-recover--parse-deadline-minute (plist-get a :deadline))
                          most-positive-fixnum))
              (b-dmin (or (my/lifeos-recover--parse-deadline-minute (plist-get b :deadline))
                          most-positive-fixnum))
              (a-def (- (my/lifeos-recover--task-intention-deficit a intentions)))
              (b-def (- (my/lifeos-recover--task-intention-deficit b intentions)))
              (a-pri (alist-get (plist-get a :priority) priority-rank 9 nil #'equal))
              (b-pri (alist-get (plist-get b :priority) priority-rank 9 nil #'equal))
              (a-imp (alist-get (plist-get a :impact) impact-rank 9 nil #'equal))
              (b-imp (alist-get (plist-get b :impact) impact-rank 9 nil #'equal))
              (a-dur (or (plist-get a :minutes) most-positive-fixnum))
              (b-dur (or (plist-get b :minutes) most-positive-fixnum))
              (a-key (list a-prot a-foc a-mode a-dmin a-def a-pri a-imp a-dur))
              (b-key (list b-prot b-foc b-mode b-dmin b-def b-pri b-imp b-dur)))
         (let ((diff (cl-loop for x in a-key for y in b-key
                              unless (= x y) return (< x y))))
           (if (not (null diff))
               diff
             (if (equal a-key b-key)
                 (string< (or (plist-get a :id) "") (or (plist-get b :id) ""))
               nil))))))))

(defun my/lifeos-recover--explain-ready-fit (task override intentions usable-minutes provenance)
  "Return a concise explanation for why TASK fits."
  (let (parts)
    (when (my/lifeos-recover--task-matches-protected-p task override)
      (push "advances protected outcome" parts))
    (when-let* ((mode (plist-get task :work-mode)))
      (if (and override (equal mode (my/lifeos-recover-override-work-mode override)))
          (push (format "matches %s mode" mode) parts)
        (push (format "%s mode" mode) parts)))
    (when-let* ((mins (plist-get task :minutes)))
      (push (if (numberp usable-minutes)
                (format "%dm fits in %dm left" mins usable-minutes)
              (format "%dm ready" mins))
            parts))
    (when (> (my/lifeos-recover--task-intention-deficit task intentions) 0)
      (push "reduces weekly intention deficit" parts))
    (when-let* ((dl (plist-get task :deadline)))
      (push (format "due %s" (my/lifeos-recover--format-deadline-short dl)) parts))
    (concat (string-join (nreverse parts) " · ")
            (if (eq provenance 'coordinator-solver)
                " (solver-backed)"
              " (local heuristic)"))))

(defun my/lifeos-recover--build-decisions (tasks projects edges evidence date now-minute)
  "Build categorized `DECISIONS' alist (`past-due', `due-soon', `known-risk')."
  (let (past-due due-soon known-risk)
    (dolist (task tasks)
      (when (member (plist-get task :state) '("TODO" "NEXT" "WAITING"))
        (let* ((id (plist-get task :id))
               (title (or (plist-get task :title) "Untitled"))
               (deadline (plist-get task :deadline))
               (d-min (my/lifeos-recover--parse-deadline-minute deadline))
               (src (my/lifeos-recover-make-source-id
                     :id id :kind 'task :title title
                     :marker (plist-get task :marker))))
          ;; Past due -> bare overdue "still needed?" prompt
          (when (my/lifeos-recover--task-bare-overdue-p task date)
            (push (my/lifeos-recover-make-decision
                   :category 'past-due
                   :title title
                   :summary (format "%s · still needed?" title)
                   :prompt "still needed?"
                   :deadline deadline
                   :reason (format "Deadline %s passed; confirm whether still needed before scheduling."
                                   (my/lifeos-recover--format-deadline-short deadline))
                   :source-id src
                   :item-data (list :task task :deadline-min d-min))
                  past-due))
          ;; Due soon (non-overdue within near horizon)
          (when (my/lifeos-recover--task-near-deadline-p task date now-minute)
            (push (my/lifeos-recover-make-decision
                   :category 'due-soon
                   :title title
                   :summary (format "%s · %s" title
                                    (my/lifeos-recover--format-deadline-short deadline))
                   :prompt "review deadline"
                   :deadline deadline
                   :reason (if (alist-get id edges nil nil #'equal)
                               "Approaching deadline with active prerequisites."
                             "Approaching deadline within 7 days.")
                   :source-id src
                   :item-data (list :task task :deadline-min d-min))
                  due-soon))
          ;; Known risk: shortfall / solver conflict / forecast conflict / missing required metadata on deadline task
          (let ((shortfall (plist-get task :shortfall-minutes))
                (diag-errors (seq-filter (lambda (d)
                                           (memq (plist-get d :severity) '(error conflict)))
                                         (plist-get task :diagnostics))))
            (cond
             ((and (numberp shortfall) (> shortfall 0))
              (push (my/lifeos-recover-make-decision
                     :category 'known-risk
                     :title title
                     :summary (format "%s · %dm short" title shortfall)
                     :prompt "inspect risk"
                     :deadline deadline
                     :reason (format "Known shortfall of %d minutes against current capacity."
                                     shortfall)
                     :source-id src
                     :item-data (list :task task :deadline-min d-min :shortfall shortfall))
                    known-risk))
             ((and diag-errors deadline)
              (let ((msg (plist-get (car diag-errors) :message)))
                (push (my/lifeos-recover-make-decision
                       :category 'known-risk
                       :title title
                       :summary (format "%s · %s" title (or msg "needs metadata"))
                       :prompt "repair metadata"
                       :deadline deadline
                       :reason (or msg "Missing planning metadata on deadline task.")
                       :source-id src
                       :item-data (list :task task :deadline-min d-min :diagnostics diag-errors))
                      known-risk))))))))
    ;; Known risk from projects (incomplete committed projects or solver conflict-involved)
    (let* ((solver-res (and (eq (my/lifeos-recover-evidence-state evidence) 'current)
                            (my/lifeos-recover-evidence-solver-result evidence)))
           (proj-results (and solver-res
                              (alist-get 'projectResults
                                         (alist-get 'baselinePortfolio solver-res)))))
      (dolist (proj projects)
        (when (eq (plist-get proj :commitment) 'committed)
          (let* ((pid (plist-get proj :id))
                 (title (or (plist-get proj :title) "Untitled project"))
                 (deadline (plist-get proj :deadline))
                 (d-min (my/lifeos-recover--parse-deadline-minute deadline))
                 (pres (and pid proj-results
                            (seq-find (lambda (p) (equal (alist-get 'projectId p) pid))
                                      proj-results)))
                 (pstatus (and pres (alist-get 'portfolioStatus pres)))
                 (src (my/lifeos-recover-make-source-id
                       :id (or pid (format "proj:%s" title))
                       :kind 'project :title title
                       :marker (plist-get proj :marker))))
            (when (or (member pstatus '("CONFLICT-INVOLVED" "AT-RISK"))
                      (eq (plist-get proj :definition-status) 'incomplete))
              (push (my/lifeos-recover-make-decision
                     :category 'known-risk
                     :title title
                     :summary (format "%s · %s" title
                                      (if (member pstatus '("CONFLICT-INVOLVED" "AT-RISK"))
                                          (downcase pstatus)
                                        "incomplete metadata"))
                     :prompt "inspect project"
                     :deadline deadline
                     :reason (if (member pstatus '("CONFLICT-INVOLVED" "AT-RISK"))
                                 "Coordinator/solver flagged project risk."
                               "Committed project has incomplete planning metadata.")
                     :source-id src
                     :item-data (list :project proj :deadline-min d-min))
                    known-risk))))))
    ;; Deterministic ordering within each category by earliest deadline then stable ID
    (let ((sort-fn
           (lambda (items)
             (sort items
                   (lambda (a b)
                     (my/lifeos-recover--tie-break<
                      (plist-get (my/lifeos-recover-decision-item-data a) :deadline-min)
                      (my/lifeos-recover-source-id-id (my/lifeos-recover-decision-source-id a))
                      (plist-get (my/lifeos-recover-decision-item-data b) :deadline-min)
                      (my/lifeos-recover-source-id-id (my/lifeos-recover-decision-source-id b))))))))
      (list (cons 'past-due (funcall sort-fn past-due))
            (cons 'due-soon (funcall sort-fn due-soon))
            (cons 'known-risk (funcall sort-fn known-risk))))))

(defun my/lifeos-recover--select-recommendation
    (tasks edges by-id transition active-clock accepted-blocks evidence
           date now-minute usable-minutes override intentions inbox-items decisions fixed-blocks)
  "Execute the reconciled 6-step recommendation pipeline and return `(REC . ALTS)'."
  (let* ((deferred (and override (my/lifeos-recover-override-deferred-ids override)))
         (ranked-ready (my/lifeos-recover--rank-ready-tasks
                        tasks edges date now-minute usable-minutes
                        transition override intentions))
         (solver-placements (my/lifeos-recover--solver-placements-for-day
                             evidence date now-minute))
         (solver-task-ids (mapcar (lambda (p) (alist-get 'taskId p)) solver-placements))
         (rec nil))
    ;; STEP 1: Imminent prep/leave transition due now
    (when (and transition (my/lifeos-recover-transition-due-now-p transition))
      (let* ((appt (my/lifeos-recover-transition-appointment-title transition))
             (leave-by (my/lifeos-recover-transition-leave-by transition))
             (switch-note (when active-clock
                            (format "Prep/leave for %s is due now; pause \"%s\" and follow checklist."
                                    appt (plist-get active-clock :title)))))
        (setq rec
              (my/lifeos-recover-make-recommendation
               :tier 1
               :kind 'prep-leave
               :title (format "Start prep for %s" appt)
               :reason (if leave-by
                           (format "Leave by %s for %s (%s)."
                                   (my/lifeos-recover--format-clock leave-by)
                                   appt
                                   (my/lifeos-recover--format-clock
                                    (my/lifeos-recover-transition-appointment-start transition)))
                         (format "Upcoming commitment %s at %s."
                                 appt
                                 (my/lifeos-recover--format-clock
                                  (my/lifeos-recover-transition-appointment-start transition))))
               :primary-action-label "Open checklist"
               :primary-action #'my/lifeos-recover-show-checklist
               :provenance 'accepted-plan
               :switch-justification switch-note
               :source-id (my/lifeos-recover-transition-source-id transition)
               :item-data (list :transition transition)))))

    ;; STEP 2: Continue active Org clock
    (when (and (null rec)
               active-clock
               (not (member (plist-get active-clock :state) '("DONE" "CANCELLED"))))
      (let* ((cid (plist-get active-clock :id))
             (title (plist-get active-clock :title))
             (src (my/lifeos-recover-make-source-id
                   :id cid :kind 'task :title title
                   :marker (plist-get active-clock :marker))))
        (setq rec
              (my/lifeos-recover-make-recommendation
               :tier 2
               :kind 'active-clock
               :title (format "Continue: %s" title)
               :reason (format "Active Org clock running (%dm elapsed); finish or pause before switching."
                               (or (plist-get active-clock :elapsed-minutes) 0))
               :primary-action-label "Visit clocked task"
               :primary-action #'my/lifeos-recover-act-on-move
               :duration-minutes (plist-get active-clock :remaining-minutes)
               :work-mode (plist-get active-clock :work-mode)
               :deadline (plist-get active-clock :deadline)
               :provenance 'accepted-plan
               :source-id src
               :item-data (list :active-clock active-clock :task (gethash cid by-id))))))

    ;; STEP 3: Current accepted block that is still actionable
    (when (null rec)
      (let ((current-block
             (seq-find
              (lambda (blk)
                (and (my/lifeos-recover-plan-block-authoritative-p blk)
                     (eq (my/lifeos-recover-plan-block-kind blk) 'accepted)
                     (<= (my/lifeos-recover-plan-block-start blk) now-minute)
                     (< now-minute (my/lifeos-recover-plan-block-end blk))
                     (not (member (my/lifeos-recover-plan-block-source-id blk) deferred))
                     (let ((task (gethash (my/lifeos-recover-plan-block-source-id blk) by-id)))
                       (or (null task)
                           (member (plist-get task :state) '("TODO" "NEXT"))))))
              accepted-blocks)))
        (when current-block
          (let* ((sid (my/lifeos-recover-plan-block-source-id current-block))
                 (task (gethash sid by-id))
                 (title (or (my/lifeos-recover-plan-block-title current-block)
                            (and task (plist-get task :title))
                            sid))
                 (src (my/lifeos-recover-make-source-id
                       :id sid :kind 'plan-block :title title
                       :marker (or (my/lifeos-recover-plan-block-marker current-block)
                                   (and task (plist-get task :marker))))))
            (setq rec
                  (my/lifeos-recover-make-recommendation
                   :tier 3
                   :kind 'accepted-block
                   :title title
                   :reason (format "Current accepted schedule block (%s-%s)."
                                   (my/lifeos-recover--format-clock
                                    (my/lifeos-recover-plan-block-start current-block))
                                   (my/lifeos-recover--format-clock
                                    (my/lifeos-recover-plan-block-end current-block)))
                   :primary-action-label "Clock in"
                   :primary-action #'my/lifeos-recover-act-on-move
                   :duration-minutes (- (my/lifeos-recover-plan-block-end current-block)
                                        now-minute)
                   :work-mode (or (my/lifeos-recover-plan-block-work-mode current-block)
                                  (and task (plist-get task :work-mode)))
                   :deadline (and task (plist-get task :deadline))
                   :provenance 'accepted-plan
                   :source-id src
                   :item-data (list :block current-block :task task)))))))

    ;; STEP 4a: Demonstrated deadline violation with actionable repair
    (when (null rec)
      (when-let* ((repairs (my/lifeos-recover--find-deadline-repairs
                            tasks evidence edges by-id override))
                  (best (car repairs))
                  (task (plist-get best :task)))
        (let ((src (my/lifeos-recover-make-source-id
                    :id (plist-get task :id) :kind 'task
                    :title (plist-get task :title)
                    :marker (plist-get task :marker)))
              (prov (plist-get best :provenance)))
          (setq rec
                (my/lifeos-recover-make-recommendation
                 :tier 4
                 :kind 'deadline-repair
                 :title (plist-get task :title)
                 :reason (plist-get best :reason)
                 :primary-action-label "Start repair"
                 :primary-action #'my/lifeos-recover-act-on-move
                 :duration-minutes (plist-get task :minutes)
                 :work-mode (plist-get task :work-mode)
                 :deadline (plist-get task :deadline)
                 :provenance prov
                 :unproved-note (unless (eq prov 'coordinator-solver)
                                  "Local evidence only; global feasibility unproved.")
                 :source-id src
                 :item-data (list :task task :repair best))))))

    ;; STEP 4b: Actionable prerequisite for a near (<=7d) deadline (verified edges only)
    (when (null rec)
      (when-let* ((prereqs (my/lifeos-recover--find-near-prerequisites
                            tasks edges by-id date now-minute override))
                  (best (car prereqs))
                  (task (plist-get best :task))
                  (target (plist-get best :target)))
        (let ((src (my/lifeos-recover-make-source-id
                    :id (plist-get task :id) :kind 'task
                    :title (plist-get task :title)
                    :marker (plist-get task :marker)))
              (prov (my/lifeos-recover-evidence-provenance evidence)))
          (setq rec
                (my/lifeos-recover-make-recommendation
                 :tier 4
                 :kind 'near-prerequisite
                 :title (plist-get task :title)
                 :reason (format "%s (due %s) depends on this prerequisite."
                                 (plist-get target :title)
                                 (my/lifeos-recover--format-deadline-short
                                  (plist-get target :deadline)))
                 :primary-action-label "Start prerequisite"
                 :primary-action #'my/lifeos-recover-act-on-move
                 :duration-minutes (plist-get task :minutes)
                 :work-mode (plist-get task :work-mode)
                 :deadline (plist-get target :deadline)
                 :provenance prov
                 :unproved-note (unless (eq prov 'coordinator-solver)
                                  "Dependency verified in Org; global schedule feasibility unproved.")
                 :source-id src
                 :item-data (list :task task :target target
                                  :chain (plist-get best :chain)
                                  :chain-titles (plist-get best :chain-titles)))))))

    ;; STEP 5a: Fitting placement from current coordinator/solver evidence
    (when (and (null rec)
               (eq (my/lifeos-recover-evidence-state evidence) 'current)
               solver-placements)
      (let* ((pref-mode (and override (my/lifeos-recover-override-work-mode override)))
             (prot-present (and override
                                (my/lifeos-recover-override-protected-outcome override)))
             (placed-tasks
              (delq nil
                    (mapcar
                     (lambda (p)
                       (let ((task (gethash (alist-get 'taskId p) by-id)))
                         (when (and task
                                    (not (member (plist-get task :id) deferred))
                                    (not (my/lifeos-recover--task-bare-overdue-p task date))
                                    (my/lifeos-recover--task-actionable-p task edges)
                                    (my/lifeos-recover--task-fits-time-p
                                     task usable-minutes transition)
                                    (or (null pref-mode)
                                        (equal (plist-get task :work-mode) pref-mode))
                                    (or (null prot-present)
                                        (my/lifeos-recover--task-matches-protected-p
                                         task override)))
                           (cons p task))))
                     solver-placements)))
             (chosen (car placed-tasks)))
        (when chosen
          (let* ((placement (car chosen))
                 (task (cdr chosen))
                 (src (my/lifeos-recover-make-source-id
                       :id (plist-get task :id) :kind 'task
                       :title (plist-get task :title)
                       :marker (plist-get task :marker))))
            (setq rec
                  (my/lifeos-recover-make-recommendation
                   :tier 5
                   :kind 'solver-placement
                   :title (plist-get task :title)
                   :reason (format "Solver-backed placement (%s-%s) fitting remaining capacity."
                                   (my/lifeos-recover--format-clock
                                    (alist-get 'start placement))
                                   (my/lifeos-recover--format-clock
                                    (alist-get 'end placement)))
                   :primary-action-label "Clock in"
                   :primary-action #'my/lifeos-recover-act-on-move
                   :duration-minutes (plist-get task :minutes)
                   :work-mode (plist-get task :work-mode)
                   :deadline (plist-get task :deadline)
                   :provenance 'coordinator-solver
                   :source-id src
                   :item-data (list :task task :placement placement)))))))

    ;; STEP 5b: Deterministic local ranking over ready tasks
    (when (and (null rec) ranked-ready)
      (let* ((task (car ranked-ready))
             (src (my/lifeos-recover-make-source-id
                   :id (plist-get task :id) :kind 'task
                   :title (plist-get task :title)
                   :marker (plist-get task :marker))))
        (setq rec
              (my/lifeos-recover-make-recommendation
               :tier 5
               :kind 'local-ready
               :title (plist-get task :title)
               :reason (my/lifeos-recover--explain-ready-fit
                        task override intentions usable-minutes 'local-heuristic)
               :primary-action-label "Clock in"
               :primary-action #'my/lifeos-recover-act-on-move
               :duration-minutes (plist-get task :minutes)
               :work-mode (plist-get task :work-mode)
               :deadline (plist-get task :deadline)
               :provenance 'local-heuristic
               :unproved-note "Local-only recommendation; global feasibility is not solver-proved."
               :source-id src
               :item-data (list :task task)))))

    ;; STEP 6: Bounded useful fallback (Task 2.5)
    (when (null rec)
      (let* ((overdue-dec (car (alist-get 'past-due decisions)))
             (first-inbox (car inbox-items))
             (next-fixed (seq-find (lambda (b)
                                     (> (my/lifeos-recover-plan-block-start b) now-minute))
                                   fixed-blocks))
             (broken-task (seq-find
                           (lambda (tk)
                             (and (member (plist-get tk :state) '("TODO" "NEXT"))
                                  (or (not (plist-get tk :eligible))
                                      (null (plist-get tk :minutes))
                                      (null (plist-get tk :work-mode)))))
                           tasks)))
        (setq rec
              (cond
               (overdue-dec
                (my/lifeos-recover-make-recommendation
                 :tier 6
                 :kind 'fallback
                 :title (format "Review overdue: %s"
                                (my/lifeos-recover-decision-title overdue-dec))
                 :reason "No ready task fits safely; confirm whether this past-due item is still needed."
                 :primary-action-label "Resolve overdue"
                 :primary-action #'my/lifeos-recover-act-on-move
                 :provenance 'fallback
                 :unproved-note "Fallback action; bare overdue dates are not assumed urgent."
                 :source-id (my/lifeos-recover-decision-source-id overdue-dec)
                 :item-data (list :fallback-kind 'overdue-relevance
                                  :decision overdue-dec)))
               (first-inbox
                (my/lifeos-recover-make-recommendation
                 :tier 6
                 :kind 'fallback
                 :title (format "Process inbox: %s" (plist-get first-inbox :title))
                 :reason "No bounded task fits current constraints; triage one inbox item."
                 :primary-action-label "Open inbox item"
                 :primary-action #'my/lifeos-recover-act-on-move
                 :provenance 'fallback
                 :unproved-note "Fallback action; no fitting ready task available."
                 :source-id (my/lifeos-recover-make-source-id
                             :id (plist-get first-inbox :id)
                             :kind 'inbox
                             :title (plist-get first-inbox :title)
                             :marker (plist-get first-inbox :marker)
                             :file (plist-get first-inbox :file)
                             :line (plist-get first-inbox :line))
                 :item-data (list :fallback-kind 'inbox :inbox-item first-inbox)))
               (next-fixed
                (my/lifeos-recover-make-recommendation
                 :tier 6
                 :kind 'fallback
                 :title (format "Review upcoming commitment: %s"
                                (my/lifeos-recover-plan-block-title next-fixed))
                 :reason (format "Next fixed commitment starts at %s; no ready task fits beforehand."
                                 (my/lifeos-recover--format-clock
                                  (my/lifeos-recover-plan-block-start next-fixed)))
                 :primary-action-label "Inspect commitment"
                 :primary-action #'my/lifeos-recover-act-on-move
                 :provenance 'fallback
                 :unproved-note "Fallback action; remaining gap too short or unmodeled."
                 :source-id (my/lifeos-recover-make-source-id
                             :id (my/lifeos-recover-plan-block-source-id next-fixed)
                             :kind 'calendar
                             :title (my/lifeos-recover-plan-block-title next-fixed)
                             :marker (my/lifeos-recover-plan-block-marker next-fixed))
                 :item-data (list :fallback-kind 'commitment-review :block next-fixed)))
               (broken-task
                (let ((err-msg (or (plist-get (car (plist-get broken-task :diagnostics)) :message)
                                   (unless (plist-get broken-task :minutes)
                                     "missing remaining duration")
                                   (unless (plist-get broken-task :work-mode)
                                     "missing work mode")
                                   "incomplete metadata")))
                  (my/lifeos-recover-make-recommendation
                   :tier 6
                   :kind 'fallback
                   :title (format "Repair metadata: %s" (plist-get broken-task :title))
                   :reason (format "Smallest blocking repair (%s) needed before selecting work safely."
                                   err-msg)
                   :primary-action-label "Groom task"
                   :primary-action #'my/lifeos-recover-act-on-move
                   :provenance 'fallback
                   :unproved-note "Metadata repair fallback; no ready task has complete duration/readiness."
                   :source-id (my/lifeos-recover-make-source-id
                               :id (plist-get broken-task :id)
                               :kind 'task
                               :title (plist-get broken-task :title)
                               :marker (plist-get broken-task :marker))
                   :item-data (list :fallback-kind 'metadata-repair :task broken-task))))
               (t
                (my/lifeos-recover-make-recommendation
                 :tier 6
                 :kind 'fallback
                 :title "Capture one next step"
                 :reason "No ready tasks, overdue items, or inbox items found for today."
                 :primary-action-label "Capture"
                 :primary-action #'org-capture
                 :provenance 'fallback
                 :unproved-note "Capture fallback."
                 :source-id (my/lifeos-recover-make-source-id
                             :id "fallback:capture" :kind 'fallback
                             :title "Capture one next step")
                 :item-data (list :fallback-kind 'capture)))))))

    ;; Build up to 5 fitting `[Ready work]' alternatives (excluding current ONE MOVE)
    (let* ((rec-id (and rec (my/lifeos-recover-recommendation-source-id rec)
                        (my/lifeos-recover-source-id-id
                         (my/lifeos-recover-recommendation-source-id rec))))
           (alt-tasks (seq-take
                       (seq-remove (lambda (tk) (equal (plist-get tk :id) rec-id))
                                   ranked-ready)
                       my/lifeos-recover-ready-alternatives-limit))
           (alts
            (mapcar
             (lambda (tk)
               (let* ((is-solver (and (eq (my/lifeos-recover-evidence-state evidence) 'current)
                                      (member (plist-get tk :id) solver-task-ids)))
                      (prov (if is-solver 'coordinator-solver 'local-heuristic)))
                 (my/lifeos-recover-make-alternative
                  :title (plist-get tk :title)
                  :duration-minutes (plist-get tk :minutes)
                  :work-mode (plist-get tk :work-mode)
                  :deadline (plist-get tk :deadline)
                  :provenance prov
                  :fit-reason (my/lifeos-recover--explain-ready-fit
                               tk override intentions usable-minutes prov)
                  :unproved-note (unless is-solver
                                   "Local heuristic fit; global feasibility unproved.")
                  :source-id (my/lifeos-recover-make-source-id
                              :id (plist-get tk :id) :kind 'task
                              :title (plist-get tk :title)
                              :marker (plist-get tk :marker))
                  :item-data (list :task tk))))
             alt-tasks)))
      (cons rec alts))))

;;; Snapshot construction & async guards (Tasks 1.2, 1.5)

(cl-defun my/lifeos-recover-build-snapshot
    (&key now analysis solver-result solver-context calendar-events
          active-clock intentions inbox-items calendar-status adapter)
  "Build an immutable `my/lifeos-recover-snapshot' from live or injected inputs."
  (let* ((now-time (or now (my/lifeos-recover--now)))
         (date (my/lifeos-recover--today-date now-time))
         (now-minute (my/lifeos-recover--time-to-minute now-time))
         (_ (my/lifeos-recover-prune-expired-overrides date))
         (override (my/lifeos-recover-get-override date))
         (analysis (or analysis
                       (condition-case nil
                           (or (and (not (bound-and-true-p my/lifeos-project-analysis-stale))
                                    (plist-get (bound-and-true-p my/lifeos-project-analysis-cache)
                                               :analysis))
                               (my/lifeos-graph-analysis))
                         (error nil))))
         (tasks (or (plist-get analysis :all-records) (plist-get analysis :records)))
         (projects (plist-get analysis :projects))
         (edges (plist-get analysis :edges))
         (by-id (let ((tbl (make-hash-table :test #'equal)))
                  (dolist (tk tasks tbl)
                    (when-let* ((id (plist-get tk :id)))
                      (puthash id tk tbl)))))
         (calendar-events (if calendar-events calendar-events
                            (my/lifeos-recover--calendar-events-for-date date)))
         (calendar-status (or calendar-status
                              (if (fboundp 'my/lifeos-agenda--calendar-status)
                                  (my/lifeos-agenda--calendar-status)
                                "UNKNOWN")))
         (active-clock (if (eq active-clock :none) nil
                         (or active-clock (my/lifeos-recover--active-clock))))
         (inbox-items (if (eq inbox-items :none) nil
                        (or inbox-items (my/lifeos-recover--inbox-items))))
         (intentions (if (eq intentions :none) nil
                       (or intentions
                           (condition-case nil
                               (my/lifeos-intention-ledger
                                (my/lifeos--current-week-start) nil analysis)
                             (error nil)))))
         (pair (if (or solver-result solver-context)
                   (cons solver-result solver-context)
                 (if (and analysis (fboundp 'my/lifeos-agenda--solver-pair))
                     (my/lifeos-agenda--solver-pair analysis)
                   (cons nil nil))))
         (s-result (car pair))
         (s-context (cdr pair))
         (plan-adapter (or adapter (my/lifeos-plan-active-adapter)))
         (plan-data (funcall (my/lifeos-plan-adapter-read-blocks-fn plan-adapter)
                             date now-minute
                             (list :tasks tasks :projects projects
                                   :calendar-events calendar-events
                                   :analysis analysis)))
         (fixed-blocks (plist-get plan-data :fixed))
         (accepted-blocks (plist-get plan-data :accepted))
         (proposed-blocks (plist-get plan-data :proposed))
         (source-fp (my/lifeos-recover--source-fingerprint
                     tasks projects calendar-events
                     (plist-get plan-data :plan-fingerprint)))
         (evidence (my/lifeos-recover--classify-evidence
                    analysis s-result s-context calendar-status source-fp))
         (transition (my/lifeos-recover--compute-transition
                      now-minute calendar-events calendar-status))
         (avail (my/lifeos-recover--availability-for-day
                 date now-minute calendar-events fixed-blocks override))
         (usable-minutes (plist-get avail :usable-minutes))
         (avail-windows (plist-get avail :windows))
         (decisions (my/lifeos-recover--build-decisions
                     tasks projects edges evidence date now-minute))
         (has-deadlines (or (seq-some (lambda (tk)
                                        (and (member (plist-get tk :state)
                                                     '("TODO" "NEXT" "WAITING"))
                                             (my/lifeos-recover--deadline-date-string
                                              (plist-get tk :deadline))))
                                      tasks)
                            (seq-some (lambda (p)
                                        (and (eq (plist-get p :commitment) 'committed)
                                             (my/lifeos-recover--deadline-date-string
                                              (plist-get p :deadline))))
                                      projects)))
         (rec-and-alts (my/lifeos-recover--select-recommendation
                        tasks edges by-id transition active-clock accepted-blocks
                        evidence date now-minute usable-minutes override
                        intentions inbox-items decisions fixed-blocks))
         (seq-num (cl-incf my/lifeos-recover--snapshot-sequence))
         (snap-id (format "recover-%s-%d" date seq-num))
         (source-index (make-hash-table :test #'equal)))
    ;; Index captured source identities so all actions resolve against snapshot
    (dolist (tk tasks)
      (when-let* ((id (plist-get tk :id)))
        (puthash id (my/lifeos-recover-make-source-id
                     :id id :kind 'task :title (plist-get tk :title)
                     :marker (plist-get tk :marker) :fingerprint source-fp)
                 source-index)))
    (dolist (p projects)
      (when-let* ((id (plist-get p :id)))
        (puthash id (my/lifeos-recover-make-source-id
                     :id id :kind 'project :title (plist-get p :title)
                     :marker (plist-get p :marker) :fingerprint source-fp)
                 source-index)))
    (dolist (ev calendar-events)
      (when-let* ((id (plist-get ev :id)))
        (puthash id (my/lifeos-recover-make-source-id
                     :id id :kind 'calendar :title (plist-get ev :title)
                     :marker (plist-get ev :marker) :fingerprint source-fp)
                 source-index)))
    (dolist (item inbox-items)
      (when-let* ((id (plist-get item :id)))
        (puthash id (my/lifeos-recover-make-source-id
                     :id id :kind 'inbox :title (plist-get item :title)
                     :marker (plist-get item :marker)
                     :file (plist-get item :file) :line (plist-get item :line)
                     :fingerprint source-fp)
                 source-index)))
    (let ((snapshot
           (my/lifeos-recover-make-snapshot
            :id snap-id
            :sequence seq-num
            :date date
            :now-minute now-minute
            :captured-at now-time
            :source-fingerprint source-fp
            :adapter-name (my/lifeos-plan-adapter-name plan-adapter)
            :stale-p nil
            :stale-reason nil
            :evidence evidence
            :override override
            :active-clock active-clock
            :transition transition
            :fixed-blocks fixed-blocks
            :accepted-blocks accepted-blocks
            :proposed-blocks proposed-blocks
            :tasks tasks
            :projects projects
            :edges edges
            :intentions intentions
            :inbox-items inbox-items
            :recommendation (car rec-and-alts)
            :decisions decisions
            :has-known-deadlines-p (and has-deadlines t)
            :alternatives (cdr rec-and-alts)
            :remaining-usable-minutes usable-minutes
            :availability-windows avail-windows
            :source-index source-index)))
      (setq my/lifeos-recover--current-snapshot snapshot)
      snapshot)))

(defun my/lifeos-recover-mark-stale (&optional reason)
  "Mark the active Recover snapshot stale without retargeting rendered source actions."
  (when my/lifeos-recover--current-snapshot
    (setf (my/lifeos-recover-snapshot-stale-p my/lifeos-recover--current-snapshot) t
          (my/lifeos-recover-snapshot-stale-reason my/lifeos-recover--current-snapshot)
          (or reason "Authoritative Org or plan input changed."))
    (when-let* ((ev (my/lifeos-recover-snapshot-evidence my/lifeos-recover--current-snapshot)))
      (when (eq (my/lifeos-recover-evidence-state ev) 'current)
        (setf (my/lifeos-recover-evidence-state ev) 'stale)))
    (when-let* ((buf (get-buffer my/lifeos-recover-buffer-name)))
      (with-current-buffer buf
        (when (eq my/lifeos-recover--buffer-snapshot my/lifeos-recover--current-snapshot)
          (my/lifeos-recover--render-overview my/lifeos-recover--buffer-snapshot))))))

(defun my/lifeos-recover-register-async-request (snapshot &optional request-id)
  "Register a pending async evidence request for SNAPSHOT and return its ID."
  (let ((req-id (or request-id
                    (format "recover-req-%d"
                            (cl-incf my/lifeos-recover--request-sequence)))))
    (puthash (my/lifeos-recover-snapshot-id snapshot) req-id
             my/lifeos-recover--pending-requests)
    req-id))

(defun my/lifeos-recover-apply-async-evidence (snapshot-id request-id solver-result
                                                           &optional solver-context source-fingerprint)
  "Apply asynchronous SOLVER-RESULT only if SNAPSHOT-ID, REQUEST-ID, and fingerprint match.
Returns non-nil when accepted; nil when rejected as stale or superseded."
  (let* ((current my/lifeos-recover--current-snapshot)
         (expected-req (and current
                            (gethash (my/lifeos-recover-snapshot-id current)
                                     my/lifeos-recover--pending-requests))))
    (when (and current
               (not (my/lifeos-recover-snapshot-stale-p current))
               (equal snapshot-id (my/lifeos-recover-snapshot-id current))
               (or (null expected-req) (equal request-id expected-req))
               (or (null source-fingerprint)
                   (equal source-fingerprint
                          (my/lifeos-recover-snapshot-source-fingerprint current))))
      (let* ((ev (my/lifeos-recover-snapshot-evidence current))
             (new-ev (my/lifeos-recover-make-evidence
                      :state 'current
                      :provenance 'coordinator-solver
                      :request-id request-id
                      :source-fingerprint (my/lifeos-recover-snapshot-source-fingerprint current)
                      :calendar-status (my/lifeos-recover-evidence-calendar-status ev)
                      :calendar-fresh-p (my/lifeos-recover-evidence-calendar-fresh-p ev)
                      :solver-result solver-result
                      :solver-context solver-context
                      :feasibility-label
                      (or (alist-get 'feasibility
                                     (alist-get 'baselinePortfolio solver-result))
                          (alist-get 'feasibility
                                     (alist-get 'baseline solver-result))
                          "UNKNOWN")
                      :unproved-reasons nil))
             (by-id (let ((tbl (make-hash-table :test #'equal)))
                      (dolist (tk (my/lifeos-recover-snapshot-tasks current) tbl)
                        (when-let* ((id (plist-get tk :id)))
                          (puthash id tk tbl)))))
             (rec-and-alts
              (my/lifeos-recover--select-recommendation
               (my/lifeos-recover-snapshot-tasks current)
               (my/lifeos-recover-snapshot-edges current)
               by-id
               (my/lifeos-recover-snapshot-transition current)
               (my/lifeos-recover-snapshot-active-clock current)
               (my/lifeos-recover-snapshot-accepted-blocks current)
               new-ev
               (my/lifeos-recover-snapshot-date current)
               (my/lifeos-recover-snapshot-now-minute current)
               (my/lifeos-recover-snapshot-remaining-usable-minutes current)
               (my/lifeos-recover-snapshot-override current)
               (my/lifeos-recover-snapshot-intentions current)
               (my/lifeos-recover-snapshot-inbox-items current)
               (my/lifeos-recover-snapshot-decisions current)
               (my/lifeos-recover-snapshot-fixed-blocks current))))
        (setf (my/lifeos-recover-snapshot-evidence current) new-ev
              (my/lifeos-recover-snapshot-recommendation current) (car rec-and-alts)
              (my/lifeos-recover-snapshot-alternatives current) (cdr rec-and-alts))
        (when-let* ((buf (get-buffer my/lifeos-recover-buffer-name)))
          (with-current-buffer buf
            (when (eq my/lifeos-recover--buffer-snapshot current)
              (my/lifeos-recover--render-overview current))))
        t))))

(defun my/lifeos-recover--handle-solver-update (request-id response context)
  "Hook called by `lifeos-solver.el' when an async solver result finishes."
  (when my/lifeos-recover--current-snapshot
    (my/lifeos-recover-apply-async-evidence
     (my/lifeos-recover-snapshot-id my/lifeos-recover--current-snapshot)
     request-id response context)))

;;; Display-buffer helpers (Task 3.5 — explicit layout, no width-guessing magic)

(defun my/lifeos-recover--separate-detail-window ()
  "Return the live window showing `*LifeOS Recover Detail*' if separate from overview."
  (let* ((ov-buf (get-buffer my/lifeos-recover-buffer-name))
         (ov-win (and ov-buf (get-buffer-window ov-buf)))
         (det-buf (get-buffer my/lifeos-recover-detail-buffer-name))
         (det-win (and det-buf (get-buffer-window det-buf))))
    (when (and (window-live-p det-win)
               (not (eq det-win ov-win)))
      det-win)))

;;; Rendering helpers (Tasks 3.1, 3.3, 3.4)

(defun my/lifeos-recover--insert-action-button (label action &optional help-echo props)
  "Insert an interactive text button LABEL calling ACTION."
  (let ((start (point)))
    (insert-text-button
     (format "[%s]" label)
     'follow-link t
     'help-echo (or help-echo label)
     'action (lambda (_btn) (call-interactively action)))
    (when props
      (add-text-properties start (point) props))))

(defun my/lifeos-recover--apply-row-properties (start end item-id item-kind source-id &optional extra)
  "Attach snapshot-bound row identity and native Org markers to START..END."
  (let* ((marker (and source-id (my/lifeos-recover-source-id-marker source-id)))
         (props (append (list 'lifeos-recover-item-id item-id
                              'lifeos-recover-item-kind item-kind
                              'lifeos-recover-source-id source-id
                              'mouse-face 'highlight
                              'rear-nonsticky t)
                        extra)))
    (when (and (markerp marker) (marker-buffer marker))
      (setq props (append (list 'org-marker marker 'org-hd-marker marker) props)))
    (add-text-properties start end props)))

(defun my/lifeos-recover--selectable-positions ()
  "Return buffer positions of all selectable rows in Recover."
  (let ((pos (point-min)) positions)
    (while (< pos (point-max))
      (when (get-text-property pos 'lifeos-recover-item-id)
        (push pos positions))
      (setq pos (next-single-property-change
                 pos 'lifeos-recover-item-id nil (point-max))))
    (nreverse positions)))

(defun my/lifeos-recover--current-item-id ()
  "Return the `lifeos-recover-item-id' at point, or nil."
  (or (get-text-property (point) 'lifeos-recover-item-id)
      (get-text-property (line-beginning-position) 'lifeos-recover-item-id)))

(defun my/lifeos-recover--find-item-position (item-id)
  "Return the buffer position matching ITEM-ID using `equal', or nil."
  (when item-id
    (let ((pos (point-min)) found)
      (while (and (< pos (point-max)) (not found))
        (when (equal (get-text-property pos 'lifeos-recover-item-id) item-id)
          (setq found pos))
        (setq pos (next-single-property-change
                   pos 'lifeos-recover-item-id nil (point-max))))
      found)))

(defun my/lifeos-recover--format-transition-lines (snapshot)
  "Return banner lines for SNAPSHOT's next prep/leave transition."
  (let* ((now-str (my/lifeos-recover--format-clock
                   (my/lifeos-recover-snapshot-now-minute snapshot)))
         (tr (my/lifeos-recover-snapshot-transition snapshot))
         (ev (my/lifeos-recover-snapshot-evidence snapshot))
         (badge (my/lifeos-recover--evidence-badge ev))
         (stale-tag (if (my/lifeos-recover-snapshot-stale-p snapshot) " · STALE" "")))
    (if (null tr)
        (list (format "%s   No timed commitments remaining today   [%s%s]"
                      now-str badge stale-tag)
              (unless (my/lifeos-recover-evidence-calendar-fresh-p ev)
                (format "        Calendar: %s (freshness unknown/unverified)"
                        (my/lifeos-recover-evidence-calendar-status ev))))
      (let* ((prep-min (my/lifeos-recover-transition-start-prep tr))
             (leave-min (my/lifeos-recover-transition-leave-by tr))
             (appt-min (my/lifeos-recover-transition-appointment-start tr))
             (until-prep (my/lifeos-recover-transition-minutes-until-prep tr))
             (until-leave (my/lifeos-recover-transition-minutes-until-leave tr))
             (until-appt (my/lifeos-recover-transition-minutes-until-appointment tr))
             (unknowns (my/lifeos-recover-transition-unknowns tr))
             (line1
              (format "%s   Start prep %s · leave %s · %s %s   [%s%s]"
                      now-str
                      (if prep-min (my/lifeos-recover--format-clock prep-min) "unknown")
                      (if leave-min (my/lifeos-recover--format-clock leave-min) "unknown")
                      (my/lifeos-recover--format-clock appt-min)
                      (my/lifeos-recover-transition-appointment-title tr)
                      badge stale-tag))
             (line2
              (cond
               ((and until-prep (<= until-prep 0))
                (format "        Prep due now (%s)"
                        (if (and until-leave (> until-leave 0))
                            (format "leave in %dm" until-leave)
                          "leave now")))
               ((numberp until-prep)
                (format "        %d min until prep" until-prep))
               ((numberp until-leave)
                (format "        %d min until leave (prep unknown)" until-leave))
               (t
                (format "        %d min until appointment (travel/prep unknown)"
                        until-appt)))))
        (delq nil
              (list line1
                    line2
                    (when unknowns
                      (format "        Unknown: %s" (car unknowns)))))))))

(defun my/lifeos-recover--render-overview (snapshot)
  "Render the calm 3-part Recover overview for SNAPSHOT in current buffer.
Preserves selected item/point and window scroll position across refreshes."
  (let* ((selected-id (my/lifeos-recover--current-item-id))
         (win (get-buffer-window (current-buffer)))
         (old-win-start (and win (window-start win)))
         (inhibit-read-only t)
         (rec (my/lifeos-recover-snapshot-recommendation snapshot))
         (decisions (my/lifeos-recover-snapshot-decisions snapshot))
         (ev (my/lifeos-recover-snapshot-evidence snapshot))
         (override (my/lifeos-recover-snapshot-override snapshot))
         (hidden-decisions 0))
    (setq-local my/lifeos-recover--buffer-snapshot snapshot)
    (erase-buffer)
    ;; Part 1: Next timed transition banner (prep/leave) + evidence state
    (let ((banner-start (point))
          (lines (my/lifeos-recover--format-transition-lines snapshot)))
      (insert (propertize (car lines) 'face
                          (if (and (my/lifeos-recover-snapshot-transition snapshot)
                                   (my/lifeos-recover-transition-due-now-p
                                    (my/lifeos-recover-snapshot-transition snapshot)))
                              'my/lifeos-recover-urgent
                            'my/lifeos-recover-banner))
              "\n")
      (when (nth 1 lines)
        (insert (nth 1 lines) " ")
        (when (my/lifeos-recover-snapshot-transition snapshot)
          (my/lifeos-recover--insert-action-button
           "checklist" #'my/lifeos-recover-show-checklist
           "Open departure/prep checklist"))
        (insert "\n"))
      (when (nth 2 lines)
        (insert (propertize (nth 2 lines) 'face 'my/lifeos-recover-muted) "\n"))
      (when (my/lifeos-recover-snapshot-transition snapshot)
        (my/lifeos-recover--apply-row-properties
         banner-start (point) "transition:next" 'transition
         (my/lifeos-recover-transition-source-id
          (my/lifeos-recover-snapshot-transition snapshot)))))
    ;; Optional single-line active ephemeral override indicator (only when set)
    (when override
      (let (parts)
        (when-let* ((rem (my/lifeos-recover-override-remaining-minutes override)))
          (push (format "%dm left" rem) parts))
        (when-let* ((wm (my/lifeos-recover-override-work-mode override)))
          (push (format "mode %s" wm) parts))
        (when-let* ((po (my/lifeos-recover-override-protected-outcome override)))
          (push (format "protect %s" (or (plist-get po :title) (plist-get po :id))) parts))
        (when-let* ((defs (my/lifeos-recover-override-deferred-ids override)))
          (push (format "%d deferred today" (length defs)) parts))
        (when parts
          (insert (propertize
                   (format "Today override (ephemeral): %s\n"
                           (string-join (nreverse parts) " · "))
                   'face 'my/lifeos-recover-muted)))))
    ;; Optional non-authoritative proposed blocks notice (only when schedule-draft proposals exist)
    (when-let* ((props (my/lifeos-recover-snapshot-proposed-blocks snapshot)))
      (insert (propertize
               (format "Schedule draft has %d unaccepted proposal(s) (non-authoritative).\n"
                       (length props))
               'face 'my/lifeos-recover-muted)))
    (insert "\n")

    ;; Part 2: ONE MOVE
    (insert (propertize "ONE MOVE\n" 'face 'my/lifeos-recover-section))
    (let ((move-start (point))
          (src (my/lifeos-recover-recommendation-source-id rec)))
      (insert (propertize (my/lifeos-recover-recommendation-title rec) 'face 'bold))
      (when-let* ((dur (my/lifeos-recover-recommendation-duration-minutes rec)))
        (insert (propertize (format " (%dm)" dur) 'face 'my/lifeos-recover-muted)))
      (when-let* ((mode (my/lifeos-recover-recommendation-work-mode rec)))
        (insert (propertize (format " · %s" mode) 'face 'my/lifeos-recover-muted)))
      (insert "\n")
      (insert (format "Why: %s\n" (my/lifeos-recover-recommendation-reason rec)))
      (when-let* ((sw (my/lifeos-recover-recommendation-switch-justification rec)))
        (insert (propertize (format "Switch: %s\n" sw) 'face 'my/lifeos-recover-urgent)))
      (when-let* ((unp (my/lifeos-recover-recommendation-unproved-note rec)))
        (insert (propertize (format "Note: %s\n" unp) 'face 'my/lifeos-recover-muted)))
      (my/lifeos-recover--insert-action-button
       (or (my/lifeos-recover-recommendation-primary-action-label rec) "Act")
       (or (my/lifeos-recover-recommendation-primary-action rec)
           #'my/lifeos-recover-act-on-move)
       "Act on ONE MOVE")
      (insert "  ")
      (my/lifeos-recover--insert-action-button
       "Details" #'my/lifeos-recover-inspect-at-point
       "Inspect evidence and details")
      (insert "\n")
      (my/lifeos-recover--apply-row-properties
       move-start (point) "move:primary" 'recommendation src
       (list 'lifeos-recover-recommendation rec)))
    (insert "\n")

    ;; Part 3: Bounded DECISIONS (at most one row per nonempty category)
    (insert (propertize "DECISIONS\n" 'face 'my/lifeos-recover-section))
    (let ((any-decision nil))
      (dolist (spec '((past-due . "Past due")
                      (due-soon . "Due soon")
                      (known-risk . "Known risk")))
        (let* ((cat (car spec))
               (label (cdr spec))
               (items (alist-get cat decisions)))
          (when items
            (setq any-decision t)
            (when (> (length items) 1)
              (cl-incf hidden-decisions (1- (length items))))
            (let* ((item (car items))
                   (row-start (point))
                   (src (my/lifeos-recover-decision-source-id item)))
              (insert (format "%-11s %s\n" label
                              (my/lifeos-recover-decision-summary item)))
              (my/lifeos-recover--apply-row-properties
               row-start (point)
               (format "decision:%s:%s" cat (my/lifeos-recover-source-id-id src))
               'decision src
               (list 'lifeos-recover-decision item))))))
      (unless any-decision
        (if (my/lifeos-recover-snapshot-has-known-deadlines-p snapshot)
            (insert (propertize "No pending decisions right now.\n"
                                'face 'my/lifeos-recover-muted))
          (insert (propertize "No known deadlines\n"
                              'face 'my/lifeos-recover-muted))))
      (when (and any-decision
                 (not (my/lifeos-recover-snapshot-has-known-deadlines-p snapshot)))
        (insert (propertize "No known deadlines\n" 'face 'my/lifeos-recover-muted))))
    (insert "\n")

    ;; Bottom explicit-action bar (progressive disclosure: one action away)
    (when (> hidden-decisions 0)
      (my/lifeos-recover--insert-action-button
       (format "Show %d more decisions" hidden-decisions)
       #'my/lifeos-recover-show-all-decisions
       "Show all hidden decision items")
      (insert "  "))
    (my/lifeos-recover--insert-action-button
     (format "Ready work (%d)" (length (my/lifeos-recover-snapshot-alternatives snapshot)))
     #'my/lifeos-recover-show-ready-work
     "Show up to 5 fitting alternatives")
    (insert "  ")
    (my/lifeos-recover--insert-action-button
     "Adjust today" #'my/lifeos-recover-check-in
     "Optional daily check-in (ephemeral)")
    (insert "  ")
    (my/lifeos-recover--insert-action-button
     "Replan from now" #'my/lifeos-replan-from-now
     "On-demand recovery for remainder of today")
    (insert "  ")
    (my/lifeos-recover--insert-action-button
     "Evidence & more" #'my/lifeos-recover-show-secondary
     "Full evidence, weekly intentions, and inbox")
    (insert "\n")
    (when (eq (my/lifeos-recover-evidence-state ev) 'unavailable)
      (insert (propertize "\nEvidence unavailable; local fallbacks active.\n"
                          'face 'my/lifeos-recover-error)))

    ;; Restore point & window scroll position
    (goto-char (point-min))
    (let ((restored (my/lifeos-recover--find-item-position selected-id)))
      (if restored
          (goto-char restored)
        (when-let* ((first-pos (my/lifeos-recover--find-item-position "move:primary")))
          (goto-char first-pos))))
    (when (and win old-win-start)
      (set-window-start win (min old-win-start (point-max)) t))))

;;; Detail & on-demand secondary disclosure views (Tasks 3.1, 3.2, 3.5)

(defun my/lifeos-recover--open-detail-buffer (snapshot view-kind render-fn &optional display-action)
  "Render DETAIL buffer using RENDER-FN and display via `display-buffer'.
When `*LifeOS Recover Detail*' is already visible in another window, reuses it
in place; otherwise obeys DISPLAY-ACTION (defaulting to
`my/lifeos-recover-detail-display-action') and `display-buffer-alist'."
  (let* ((ov-buf (get-buffer my/lifeos-recover-buffer-name))
         (ov-win (and ov-buf (get-buffer-window ov-buf)))
         (return-state
          (when ov-buf
            (with-current-buffer ov-buf
              (list :item-id (my/lifeos-recover--current-item-id)
                    :point (point)
                    :window-start (and ov-win (window-start ov-win))
                    :snapshot-id (my/lifeos-recover-snapshot-id snapshot)))))
         (det-buf (get-buffer-create my/lifeos-recover-detail-buffer-name))
         (action (or display-action my/lifeos-recover-detail-display-action))
         (det-win (display-buffer det-buf action))
         (same-window-p (or (null ov-win)
                            (not (window-live-p ov-win))
                            (eq det-win ov-win))))
    (with-current-buffer det-buf
      (my/lifeos-recover-detail-mode)
      (setq-local my/lifeos-recover--buffer-snapshot snapshot
                  my/lifeos-recover--detail-view view-kind
                  my/lifeos-recover--return-state (when same-window-p return-state))
      (let ((inhibit-read-only t))
        (erase-buffer)
        (when same-window-p
          (my/lifeos-recover--insert-action-button
           "Back" #'my/lifeos-recover-back
           "Return to Recover overview at the same item and scroll")
          (insert "\n\n"))
        (funcall render-fn)
        (goto-char (point-min))))
    (when (and same-window-p (window-live-p det-win))
      (select-window det-win)
      (set-buffer det-buf))
    det-buf))

(defun my/lifeos-recover--render-item-detail (snapshot item-kind item-obj source-id)
  "Insert detail and evidence for ITEM-OBJ into the current detail buffer."
  (let ((ev (my/lifeos-recover-snapshot-evidence snapshot)))
    (insert (propertize
             (format "Evidence · %s\n"
                     (or (and source-id (my/lifeos-recover-source-id-title source-id))
                         "Selected item"))
             'face 'my/lifeos-recover-section))
    (insert (format "Evidence state: %s   Feasibility: %s   Calendar: %s\n\n"
                    (my/lifeos-recover--evidence-badge ev)
                    (or (my/lifeos-recover-evidence-feasibility-label ev) "UNPROVED")
                    (my/lifeos-recover-evidence-calendar-status ev)))
    (pcase item-kind
      ('recommendation
       (let* ((rec item-obj)
              (data (my/lifeos-recover-recommendation-item-data rec))
              (chain-titles (plist-get data :chain-titles)))
         (insert (format "Recommendation (Tier %d · %s)\n"
                         (my/lifeos-recover-recommendation-tier rec)
                         (my/lifeos-recover-recommendation-provenance rec)))
         (insert (format "Reason: %s\n" (my/lifeos-recover-recommendation-reason rec)))
         (when chain-titles
           (insert (format "\nDependency chain:\n  %s\n  ↑ you are here\n"
                           (string-join chain-titles " → "))))
         (when-let* ((dl (my/lifeos-recover-recommendation-deadline rec)))
           (insert (format "Deadline: %s\n" dl)))
         (when-let* ((dur (my/lifeos-recover-recommendation-duration-minutes rec)))
           (insert (format "Duration: %d minutes\n" dur)))
         (when-let* ((wm (my/lifeos-recover-recommendation-work-mode rec)))
           (insert (format "Work mode: %s\n" wm)))
         (when-let* ((unp (my/lifeos-recover-recommendation-unproved-note rec)))
           (insert (propertize (format "\nNote: %s\n" unp) 'face 'my/lifeos-recover-muted)))))
      ('decision
       (let ((dec item-obj))
         (insert (format "Category: %s\n" (my/lifeos-recover-decision-category dec)))
         (insert (format "Prompt: %s\n" (my/lifeos-recover-decision-prompt dec)))
         (insert (format "Why: %s\n" (my/lifeos-recover-decision-reason dec)))
         (when-let* ((dl (my/lifeos-recover-decision-deadline dec)))
           (insert (format "Deadline: %s\n" dl)))))
      ('transition
       (my/lifeos-recover--render-checklist-body snapshot))
      (_
       (insert "Select an item to inspect its evidence.\n")))
    (when (my/lifeos-recover-evidence-unproved-reasons ev)
      (insert "\nUnproved assumptions:\n")
      (dolist (r (my/lifeos-recover-evidence-unproved-reasons ev))
        (insert (format "  - %s\n" r))))
    (insert "\n")
    (when (and source-id (my/lifeos-recover-source-id-marker source-id))
      (let ((start (point)))
        (my/lifeos-recover--insert-action-button
         "Visit Org heading" #'my/lifeos-recover-visit-source
         "Visit snapshot-bound Org heading")
        (my/lifeos-recover--apply-row-properties
         start (point) "detail:source" 'source source-id))
      (insert "  "))
    (when (eq item-kind 'decision)
      (let ((start (point)))
        (my/lifeos-recover--insert-action-button
         "Resolve decision" #'my/lifeos-recover-resolve-decision
         "Resolve this decision item")
        (my/lifeos-recover--apply-row-properties
         start (point) "detail:resolve" 'decision source-id
         (list 'lifeos-recover-decision item-obj)))
      (insert "  "))
    (my/lifeos-recover--insert-action-button
     "Refresh" #'my/lifeos-recover-refresh
     "Refresh Recover from current state")
    (insert "\n")))

(defun my/lifeos-recover--render-checklist-body (snapshot)
  "Render departure/prep checklist and explicit unknowns for SNAPSHOT."
  (let ((tr (my/lifeos-recover-snapshot-transition snapshot)))
    (insert (propertize "Prep & Departure Checklist\n" 'face 'my/lifeos-recover-section))
    (if (null tr)
        (insert "No upcoming timed appointment for today.\n")
      (insert (format "Appointment: %s at %s\n"
                      (my/lifeos-recover-transition-appointment-title tr)
                      (my/lifeos-recover--format-clock
                       (my/lifeos-recover-transition-appointment-start tr))))
      (insert (format "Start prep:  %s   Leave by: %s   Attendance: %s\n"
                      (my/lifeos-recover--format-clock
                       (my/lifeos-recover-transition-start-prep tr))
                      (my/lifeos-recover--format-clock
                       (my/lifeos-recover-transition-leave-by tr))
                      (my/lifeos-recover-transition-attendance tr)))
      (insert (format "Allowances:  prep=%s  margin=%s  travel=%s\n\n"
                      (if-let* ((v (my/lifeos-recover-transition-prep-minutes tr)))
                          (format "%dm" v) "unknown")
                      (if-let* ((v (my/lifeos-recover-transition-margin-minutes tr)))
                          (format "%dm" v) "unknown")
                      (if-let* ((v (my/lifeos-recover-transition-travel-minutes tr)))
                          (format "%dm" v) "unknown")))
      (if-let* ((items (my/lifeos-recover-transition-checklist tr)))
          (progn
            (insert "Checklist:\n")
            (dolist (item items)
              (insert (format "  [ ] %s\n" item))))
        (insert "No checklist items declared on this appointment.\n"))
      (when-let* ((unknowns (my/lifeos-recover-transition-unknowns tr)))
        (insert "\nMissing assumptions / unknowns:\n")
        (dolist (u unknowns)
          (insert (format "  - %s\n" u))))
      (insert (propertize
               "\nReminder: A countdown is not a promise of a cross-device alarm.\n"
               'face 'my/lifeos-recover-muted)))))

(defun my/lifeos-recover-show-checklist ()
  "Open the prep/leave checklist and unknowns in the detail surface."
  (interactive)
  (let ((snapshot (or my/lifeos-recover--buffer-snapshot
                      my/lifeos-recover--current-snapshot
                      (my/lifeos-recover-build-snapshot))))
    (my/lifeos-recover--open-detail-buffer
     snapshot 'checklist
     (lambda () (my/lifeos-recover--render-checklist-body snapshot)))))

(defun my/lifeos-recover-show-ready-work ()
  "Open up to five fitting `[Ready work]' alternatives on demand."
  (interactive)
  (let ((snapshot (or my/lifeos-recover--buffer-snapshot
                      my/lifeos-recover--current-snapshot
                      (my/lifeos-recover-build-snapshot))))
    (my/lifeos-recover--open-detail-buffer
     snapshot 'ready-work
     (lambda ()
       (insert (propertize "Ready work (bounded to 5 alternatives)\n"
                           'face 'my/lifeos-recover-section))
       (let ((alts (my/lifeos-recover-snapshot-alternatives snapshot)))
         (if (null alts)
             (insert "No additional fitting ready tasks for current constraints.\n")
           (dolist (alt alts)
             (let ((start (point))
                   (src (my/lifeos-recover-alternative-source-id alt)))
               (insert (format "• %s (%dm · %s · %s)\n"
                               (my/lifeos-recover-alternative-title alt)
                               (or (my/lifeos-recover-alternative-duration-minutes alt) 0)
                               (or (my/lifeos-recover-alternative-work-mode alt) "any")
                               (my/lifeos-recover-alternative-provenance alt)))
               (insert (format "  Why: %s\n"
                               (my/lifeos-recover-alternative-fit-reason alt)))
               (when-let* ((unp (my/lifeos-recover-alternative-unproved-note alt)))
                 (insert (propertize (format "  Note: %s\n" unp)
                                     'face 'my/lifeos-recover-muted)))
               (my/lifeos-recover--apply-row-properties
                start (point)
                (format "alt:%s" (my/lifeos-recover-source-id-id src))
                'alternative src
                (list 'lifeos-recover-alternative alt))))))))))

(defun my/lifeos-recover-show-all-decisions ()
  "Show all decision items across Past due, Due soon, and Known risk."
  (interactive)
  (let ((snapshot (or my/lifeos-recover--buffer-snapshot
                      my/lifeos-recover--current-snapshot
                      (my/lifeos-recover-build-snapshot))))
    (my/lifeos-recover--open-detail-buffer
     snapshot 'decisions
     (lambda ()
       (insert (propertize "All Decisions\n" 'face 'my/lifeos-recover-section))
       (let ((decisions (my/lifeos-recover-snapshot-decisions snapshot)))
         (dolist (spec '((past-due . "Past due")
                         (due-soon . "Due soon")
                         (known-risk . "Known risk")))
           (when-let* ((items (alist-get (car spec) decisions)))
             (insert (format "\n%s (%d)\n" (cdr spec) (length items)))
             (dolist (item items)
               (let ((start (point))
                     (src (my/lifeos-recover-decision-source-id item)))
                 (insert (format "  • %s\n    %s\n"
                                 (my/lifeos-recover-decision-summary item)
                                 (my/lifeos-recover-decision-reason item)))
                 (my/lifeos-recover--apply-row-properties
                  start (point)
                  (format "decision:%s:%s" (car spec)
                          (my/lifeos-recover-source-id-id src))
                  'decision src
                  (list 'lifeos-recover-decision item)))))))))))

(defun my/lifeos-recover-show-secondary ()
  "Show full evidence/feasibility, weekly intention progress, and inbox items."
  (interactive)
  (let ((snapshot (or my/lifeos-recover--buffer-snapshot
                      my/lifeos-recover--current-snapshot
                      (my/lifeos-recover-build-snapshot))))
    (my/lifeos-recover--open-detail-buffer
     snapshot 'secondary
     (lambda ()
       (let ((ev (my/lifeos-recover-snapshot-evidence snapshot))
             (intentions (my/lifeos-recover-snapshot-intentions snapshot))
             (inbox (my/lifeos-recover-snapshot-inbox-items snapshot))
             (accepted (my/lifeos-recover-snapshot-accepted-blocks snapshot))
             (proposed (my/lifeos-recover-snapshot-proposed-blocks snapshot)))
         (insert (propertize "Evidence & Plan Context\n" 'face 'my/lifeos-recover-section))
         (insert (format "Evidence: %s  |  Feasibility: %s  |  Calendar: %s  |  Adapter: %s\n"
                         (my/lifeos-recover--evidence-badge ev)
                         (or (my/lifeos-recover-evidence-feasibility-label ev) "UNPROVED")
                         (my/lifeos-recover-evidence-calendar-status ev)
                         (my/lifeos-recover-snapshot-adapter-name snapshot)))
         (insert (format "Remaining usable capacity: %s\n"
                         (if-let* ((m (my/lifeos-recover-snapshot-remaining-usable-minutes snapshot)))
                             (format "%d minutes" m)
                           "unknown")))
         (when accepted
           (insert (format "\nAccepted blocks today (%d):\n" (length accepted)))
           (dolist (b accepted)
             (insert (format "  %s-%s  [ACCEPTED]  %s\n"
                             (my/lifeos-recover--format-clock (my/lifeos-recover-plan-block-start b))
                             (my/lifeos-recover--format-clock (my/lifeos-recover-plan-block-end b))
                             (my/lifeos-recover-plan-block-title b)))))
         (when proposed
           (insert (format "\nProposed draft blocks (%d · non-authoritative):\n" (length proposed)))
           (dolist (b proposed)
             (insert (format "  %s-%s  [PROPOSED]  %s\n"
                             (my/lifeos-recover--format-clock (my/lifeos-recover-plan-block-start b))
                             (my/lifeos-recover--format-clock (my/lifeos-recover-plan-block-end b))
                             (my/lifeos-recover-plan-block-title b)))))
         (insert "\n")
         (insert (propertize "Weekly Intention Progress\n" 'face 'my/lifeos-recover-section))
         (if (null intentions)
             (insert "No weekly allocation targets configured.\n")
           (dolist (row intentions)
             (insert (format "  • %-20s actual %dm  target %s  remaining %s\n"
                             (plist-get row :name)
                             (or (plist-get row :actual) 0)
                             (if-let* ((tg (plist-get row :target))) (format "%dm" tg) "-")
                             (if-let* ((tr (plist-get row :target-remaining)))
                                 (format "%dm" tr) "-")))))
         (insert "\n")
         (insert (propertize (format "Incomplete Inbox Items (%d)\n" (length inbox))
                             'face 'my/lifeos-recover-section))
         (if (null inbox)
             (insert "No incomplete inbox items.\n")
           (dolist (item inbox)
             (let ((start (point))
                   (src (my/lifeos-recover-make-source-id
                         :id (plist-get item :id) :kind 'inbox
                         :title (plist-get item :title)
                         :marker (plist-get item :marker)
                         :file (plist-get item :file)
                         :line (plist-get item :line))))
               (insert (format "  • %s\n" (plist-get item :title)))
               (my/lifeos-recover--apply-row-properties
                start (point) (format "inbox:%s" (plist-get item :id))
                'inbox src)))))))))

;;; Interactive commands & source-bound actions (Tasks 2.1, 3.2, 3.4, 3.5)

(defun my/lifeos-recover-back ()
  "Return from detail to Recover overview.
If `*LifeOS Recover*' is visible in another window, closes detail and focuses
overview; if detail replaced overview in the same window, restores the overview
at the exact selected item and scroll position."
  (interactive)
  (let* ((ret my/lifeos-recover--return-state)
         (ov-buf (get-buffer my/lifeos-recover-buffer-name))
         (ov-win (and ov-buf (get-buffer-window ov-buf)))
         (det-buf (get-buffer my/lifeos-recover-detail-buffer-name))
         (det-win (and det-buf (get-buffer-window det-buf))))
    (unless ov-buf
      (user-error "Recover overview buffer is no longer open"))
    (if (and (window-live-p ov-win) (window-live-p det-win)
             (not (eq ov-win det-win)))
        (progn
          (quit-window nil det-win)
          (when (window-live-p ov-win)
            (select-window ov-win))
          (set-buffer ov-buf))
      (let ((win (display-buffer-same-window ov-buf nil)))
        (when (window-live-p win)
          (select-window win))
        (set-buffer ov-buf)
        (when ret
          (let* ((item-id (plist-get ret :item-id))
                 (saved-pt (plist-get ret :point))
                 (saved-start (plist-get ret :window-start))
                 (pos (my/lifeos-recover--find-item-position item-id)))
            (cond
             (pos (goto-char pos))
             ((and (integerp saved-pt) (<= saved-pt (point-max)))
              (goto-char saved-pt)))
            (when (and (integerp saved-start) (window-live-p win))
              (set-window-start win (min saved-start (point-max)) t))))))))

(defun my/lifeos-recover-toggle-detail ()
  "Explicitly open or close a side-by-side detail pane for Recover.
Uses standard `display-buffer-in-direction' rather than automatic frame-width
splitting; subsequent detail actions reuse the open detail window in place."
  (interactive)
  (let* ((ov-buf (get-buffer my/lifeos-recover-buffer-name))
         (ov-win (and ov-buf (get-buffer-window ov-buf)))
         (sep-det-win (my/lifeos-recover--separate-detail-window)))
    (if sep-det-win
        (progn
          (quit-window nil sep-det-win)
          (when (window-live-p ov-win)
            (select-window ov-win)))
      (let* ((snapshot (or my/lifeos-recover--buffer-snapshot
                           my/lifeos-recover--current-snapshot
                           (my/lifeos-recover-build-snapshot)))
             (kind (or (get-text-property (point) 'lifeos-recover-item-kind)
                       (get-text-property (line-beginning-position) 'lifeos-recover-item-kind)
                       'recommendation))
             (src (my/lifeos-recover--source-at-point))
             (obj (pcase kind
                    ('recommendation
                     (or (get-text-property (point) 'lifeos-recover-recommendation)
                         (my/lifeos-recover-snapshot-recommendation snapshot)))
                    ('decision
                     (or (get-text-property (point) 'lifeos-recover-decision)
                         (get-text-property (line-beginning-position) 'lifeos-recover-decision)))
                    ('transition (my/lifeos-recover-snapshot-transition snapshot))
                    (_ (my/lifeos-recover-snapshot-recommendation snapshot)))))
        (my/lifeos-recover--open-detail-buffer
         snapshot kind
         (lambda () (my/lifeos-recover--render-item-detail snapshot kind obj src))
         '((display-buffer-reuse-window display-buffer-in-direction)
           (direction . right)))))))

(defun my/lifeos-recover--source-at-point ()
  "Return captured `my/lifeos-recover-source-id' at point or for current ONE MOVE."
  (or (get-text-property (point) 'lifeos-recover-source-id)
      (get-text-property (line-beginning-position) 'lifeos-recover-source-id)
      (when-let* ((snap (or my/lifeos-recover--buffer-snapshot
                            my/lifeos-recover--current-snapshot))
                  (rec (my/lifeos-recover-snapshot-recommendation snap)))
        (my/lifeos-recover-recommendation-source-id rec))))

(defun my/lifeos-recover-visit-source (&optional source-id)
  "Visit the Org heading captured in SOURCE-ID (bound to the rendered snapshot)."
  (interactive)
  (let* ((src (or source-id (my/lifeos-recover--source-at-point)))
         (marker (and src (my/lifeos-recover-source-id-marker src))))
    (unless (and (markerp marker) (marker-buffer marker))
      (user-error "Selected item has no live snapshot-bound Org marker"))
    (pop-to-buffer (marker-buffer marker))
    (goto-char marker)
    (when (derived-mode-p 'org-mode)
      (org-show-context))))

(defun my/lifeos-recover-act-on-move ()
  "Act on or clock the item at point (or primary `ONE MOVE'), then refresh Recover."
  (interactive)
  (let* ((snapshot (or my/lifeos-recover--buffer-snapshot
                       my/lifeos-recover--current-snapshot))
         (rec (or (get-text-property (point) 'lifeos-recover-recommendation)
                  (and snapshot (my/lifeos-recover-snapshot-recommendation snapshot))))
         (kind (or (get-text-property (point) 'lifeos-recover-item-kind)
                   (and rec 'recommendation)))
         (src (my/lifeos-recover--source-at-point)))
    (cond
     ((and (eq kind 'recommendation) rec
           (eq (my/lifeos-recover-recommendation-kind rec) 'prep-leave))
      (my/lifeos-recover-show-checklist))
     ((and (eq kind 'recommendation) rec
           (eq (my/lifeos-recover-recommendation-kind rec) 'fallback)
           (eq (plist-get (my/lifeos-recover-recommendation-item-data rec) :fallback-kind)
               'capture))
      (call-interactively #'org-capture)
      (my/lifeos-recover-refresh))
     ((and src (markerp (my/lifeos-recover-source-id-marker src))
           (marker-buffer (my/lifeos-recover-source-id-marker src)))
      (let ((marker (my/lifeos-recover-source-id-marker src)))
        (with-current-buffer (marker-buffer marker)
          (save-excursion
            (goto-char marker)
            (when (derived-mode-p 'org-mode)
              (org-back-to-heading t)
              (cond
               ((and (eq kind 'recommendation) rec
                     (eq (my/lifeos-recover-recommendation-kind rec) 'fallback)
                     (eq (plist-get (my/lifeos-recover-recommendation-item-data rec)
                                    :fallback-kind)
                         'metadata-repair)
                     (fboundp 'my/lifeos-groom-task))
                (call-interactively #'my/lifeos-groom-task))
               ((and (member (org-get-todo-state) '("TODO" "NEXT"))
                     (fboundp 'org-clock-in))
                (org-clock-in))
               (t (my/lifeos-recover-visit-source src))))))
        (my/lifeos-recover-refresh)))
     (t (user-error "No actionable source bound to this snapshot item")))))

(defun my/lifeos-recover-resolve-decision (&optional action)
  "Resolve the decision row at point with explicit user choice."
  (interactive)
  (let* ((dec (or (get-text-property (point) 'lifeos-recover-decision)
                  (get-text-property (line-beginning-position) 'lifeos-recover-decision)))
         (src (and dec (my/lifeos-recover-decision-source-id dec))))
    (unless dec
      (user-error "Point is not on a Recover decision row"))
    (let* ((choice (or action
                       (completing-read
                        (format "Resolve \"%s\" (%s): "
                                (my/lifeos-recover-decision-title dec)
                                (my/lifeos-recover-decision-prompt dec))
                        '("Visit Org heading" "Mark DONE" "Cancel / no longer needed"
                          "Defer for today (ephemeral)")
                        nil t)))
           (marker (and src (my/lifeos-recover-source-id-marker src))))
      (pcase choice
        ("Visit Org heading"
         (my/lifeos-recover-visit-source src))
        ("Mark DONE"
         (unless (and (markerp marker) (marker-buffer marker))
           (user-error "No Org marker bound to decision"))
         (with-current-buffer (marker-buffer marker)
           (save-excursion
             (goto-char marker)
             (org-todo "DONE")))
         (my/lifeos-recover-refresh))
        ("Cancel / no longer needed"
         (unless (and (markerp marker) (marker-buffer marker))
           (user-error "No Org marker bound to decision"))
         (with-current-buffer (marker-buffer marker)
           (save-excursion
             (goto-char marker)
             (org-todo "CANCELLED")))
         (my/lifeos-recover-refresh))
        ("Defer for today (ephemeral)"
         (let* ((existing (my/lifeos-recover-get-override))
                (defs (cons (my/lifeos-recover-source-id-id src)
                            (and existing
                                 (my/lifeos-recover-override-deferred-ids existing)))))
           (my/lifeos-recover-set-override :deferred-ids defs :merge t)
           (my/lifeos-recover-refresh)))))))

(defun my/lifeos-recover-inspect-at-point ()
  "Open evidence/detail for the selected item at point."
  (interactive)
  (let* ((snapshot (or my/lifeos-recover--buffer-snapshot
                       my/lifeos-recover--current-snapshot
                       (my/lifeos-recover-build-snapshot)))
         (kind (or (get-text-property (point) 'lifeos-recover-item-kind)
                   (get-text-property (line-beginning-position) 'lifeos-recover-item-kind)
                   'recommendation))
         (src (my/lifeos-recover--source-at-point))
         (obj (pcase kind
                ('recommendation
                 (or (get-text-property (point) 'lifeos-recover-recommendation)
                     (my/lifeos-recover-snapshot-recommendation snapshot)))
                ('decision
                 (or (get-text-property (point) 'lifeos-recover-decision)
                     (get-text-property (line-beginning-position) 'lifeos-recover-decision)))
                ('transition (my/lifeos-recover-snapshot-transition snapshot))
                (_ (my/lifeos-recover-snapshot-recommendation snapshot)))))
    (my/lifeos-recover--open-detail-buffer
     snapshot kind
     (lambda () (my/lifeos-recover--render-item-detail snapshot kind obj src)))))

(defun my/lifeos-recover-check-in ()
  "Optional date-scoped check-in for remaining time, work mode, and one protected outcome.
Never required on Recover entry; never alters recurring policy or Org files."
  (interactive)
  (let* ((snapshot (or my/lifeos-recover--buffer-snapshot
                       my/lifeos-recover--current-snapshot))
         (existing (my/lifeos-recover-get-override))
         (rem-input (read-string
                     (format "Remaining usable minutes today (blank to keep/clear%s): "
                             (if (and existing
                                      (my/lifeos-recover-override-remaining-minutes existing))
                                 (format ", currently %d"
                                         (my/lifeos-recover-override-remaining-minutes existing))
                               ""))))
         (rem-mins (unless (string-empty-p (string-trim rem-input))
                     (string-to-number (string-trim rem-input))))
         (mode-choice (completing-read
                       "Current work mode (optional): "
                       (cons "" my/lifeos-work-mode-values) nil t nil nil
                       (or (and existing (my/lifeos-recover-override-work-mode existing)) "")))
         (mode (unless (string-empty-p mode-choice) mode-choice))
         (outcome-candidates
          (append '("")
                  (mapcar (lambda (tk) (or (plist-get tk :title) (plist-get tk :id)))
                          (and snapshot (my/lifeos-recover-snapshot-tasks snapshot)))
                  (mapcar (lambda (p) (or (plist-get p :title) (plist-get p :id)))
                          (and snapshot (my/lifeos-recover-snapshot-projects snapshot)))))
         (outcome-choice (completing-read
                          "One protected outcome today (optional): "
                          (delete-dups outcome-candidates) nil nil))
         (protected
          (unless (string-empty-p (string-trim outcome-choice))
            (let ((match (or (seq-find (lambda (tk) (equal (plist-get tk :title) outcome-choice))
                                       (and snapshot (my/lifeos-recover-snapshot-tasks snapshot)))
                             (seq-find (lambda (p) (equal (plist-get p :title) outcome-choice))
                                       (and snapshot (my/lifeos-recover-snapshot-projects snapshot))))))
              (list :id (and match (plist-get match :id))
                    :title outcome-choice)))))
    (my/lifeos-recover-set-override
     :remaining-minutes rem-mins
     :work-mode mode
     :protected-outcome protected
     :merge nil)
    (message "Recorded ephemeral overrides for today (recurring policy unchanged).")
    (when (get-buffer my/lifeos-recover-buffer-name)
      (my/lifeos-recover-refresh))))

(defun my/lifeos-recover-next-item ()
  "Move point to the next selectable Recover row."
  (interactive)
  (let ((positions (my/lifeos-recover--selectable-positions)))
    (when positions
      (goto-char (or (seq-find (lambda (p) (> p (point))) positions)
                     (car positions))))))

(defun my/lifeos-recover-previous-item ()
  "Move point to the previous selectable Recover row."
  (interactive)
  (let ((positions (my/lifeos-recover--selectable-positions)))
    (when positions
      (goto-char (or (seq-find (lambda (p) (< p (point))) (reverse positions))
                     (car (last positions)))))))

(defun my/lifeos-recover-help ()
  "Open contextual help for LifeOS Recover and on-demand Replan."
  (interactive)
  (with-help-window "*LifeOS Recover Help*"
    (princ "LifeOS Recover — Zero-Ceremony Daily Entry\n")
    (princ "==========================================\n\n")
    (princ "First screen shows only:\n")
    (princ "  1. Next timed commitment worked backwards (start prep / leave by).\n")
    (princ "  2. ONE MOVE with its concise reason and primary action.\n")
    (princ "  3. Bounded DECISIONS (at most one row per nonempty category).\n\n")
    (princ "Commands (command names first):\n")
    (princ "  RET   my/lifeos-recover-inspect-at-point  Inspect item evidence/detail\n")
    (princ "  x/c   my/lifeos-recover-act-on-move       Act on or clock ONE MOVE\n")
    (princ "  v     my/lifeos-recover-visit-source      Visit snapshot-bound Org heading\n")
    (princ "  d     my/lifeos-recover-resolve-decision  Resolve decision row at point\n")
    (princ "  w     my/lifeos-recover-show-ready-work   Open up to 5 fitting alternatives\n")
    (princ "  l     my/lifeos-recover-show-checklist    Open prep/leave checklist & unknowns\n")
    (princ "  e     my/lifeos-recover-show-secondary    Evidence, intentions, and inbox\n")
    (princ "  a     my/lifeos-recover-check-in          Optional daily check-in (ephemeral)\n")
    (princ "  C     my/lifeos-recover-reset-override    Reset today's ephemeral overrides\n")
    (princ "  R     my/lifeos-replan-from-now           On-demand Replan from now\n")
    (princ "  g/r   my/lifeos-recover-refresh           Refresh Recover snapshot\n")
    (princ "  |     my/lifeos-recover-toggle-detail     Toggle side-by-side detail pane\n")
    (princ "  b     my/lifeos-recover-back              Return to overview / close detail\n")
    (princ "  n/p   next/previous selectable item\n")
    (princ "  h/?   my/lifeos-recover-help              This help window\n")
    (princ "  q     quit-window                         Quit Recover\n\n")
    (princ "Window layout:\n")
    (princ "  Recover opens in one window and never auto-splits your frame. Detail obeys\n")
    (princ "  `display-buffer' (reusing an open detail pane if visible, or opening in\n")
    (princ "  place with [Back]). Press | anytime to toggle a side-by-side detail pane.\n\n")
    (princ "Ephemeral vs. durable state:\n")
    (princ "  Daily check-in and pre-draft session focus overrides expire at local-day\n")
    (princ "  rollover or Emacs restart. They never rewrite recurring policy or Org\n")
    (princ "  scheduling fields and are not a second accepted schedule.\n")))

;;; Modes & keymaps

(defvar my/lifeos-recover-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (dolist (binding '(("RET" . my/lifeos-recover-inspect-at-point)
                       ("x"   . my/lifeos-recover-act-on-move)
                       ("c"   . my/lifeos-recover-act-on-move)
                       ("v"   . my/lifeos-recover-visit-source)
                       ("d"   . my/lifeos-recover-resolve-decision)
                       ("w"   . my/lifeos-recover-show-ready-work)
                       ("l"   . my/lifeos-recover-show-checklist)
                       ("e"   . my/lifeos-recover-show-secondary)
                       ("a"   . my/lifeos-recover-check-in)
                       ("C"   . my/lifeos-recover-reset-override)
                       ("R"   . my/lifeos-replan-from-now)
                       ("g"   . my/lifeos-recover-refresh)
                       ("r"   . my/lifeos-recover-refresh)
                       ("|"   . my/lifeos-recover-toggle-detail)
                       ("n"   . my/lifeos-recover-next-item)
                       ("p"   . my/lifeos-recover-previous-item)
                       ("TAB" . my/lifeos-recover-next-item)
                       ("h"   . my/lifeos-recover-help)
                       ("?"   . my/lifeos-recover-help)
                       ("q"   . quit-window)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map)
  "Keymap for `my/lifeos-recover-mode'.")

(define-derived-mode my/lifeos-recover-mode special-mode "LifeOS-Recover"
  "Calm, responsive LifeOS Recover/Today overview mode."
  (setq-local truncate-lines nil
              word-wrap t)
  (visual-line-mode 1))

(defvar my/lifeos-recover-detail-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map my/lifeos-recover-mode-map)
    (define-key map (kbd "b") #'my/lifeos-recover-back)
    (define-key map (kbd "q") #'my/lifeos-recover-back)
    map)
  "Keymap for `my/lifeos-recover-detail-mode'.")

(define-derived-mode my/lifeos-recover-detail-mode special-mode "LifeOS-Detail"
  "Detail and secondary disclosure mode for LifeOS Recover."
  (setq-local truncate-lines nil
              word-wrap t)
  (visual-line-mode 1))

;;; Entry points

(defun my/lifeos-recover-refresh (&optional snapshot)
  "Rebuild (or apply SNAPSHOT) and redraw Recover in place.
If `*LifeOS Recover Detail*' is already visible in a separate window, updates
it in place without rearranging windows."
  (interactive)
  (let* ((snap (or snapshot (my/lifeos-recover-build-snapshot)))
         (ov-buf (get-buffer-create my/lifeos-recover-buffer-name)))
    (with-current-buffer ov-buf
      (unless (derived-mode-p 'my/lifeos-recover-mode)
        (my/lifeos-recover-mode))
      (my/lifeos-recover--render-overview snap))
    (when (my/lifeos-recover--separate-detail-window)
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (my/lifeos-recover--open-detail-buffer
         snap 'recommendation
         (lambda ()
           (my/lifeos-recover--render-item-detail
            snap 'recommendation rec
            (my/lifeos-recover-recommendation-source-id rec))))))
    snap))

(defun my/lifeos-recover (&optional snapshot)
  "Open the calm LifeOS Recover/Today surface in the current window.
Never auto-splits the frame; if `*LifeOS Recover Detail*' is already visible
in another window, updates it in place."
  (interactive)
  (let* ((snap (or snapshot (my/lifeos-recover-build-snapshot)))
         (ov-buf (get-buffer-create my/lifeos-recover-buffer-name)))
    (with-current-buffer ov-buf
      (unless (derived-mode-p 'my/lifeos-recover-mode)
        (my/lifeos-recover-mode))
      (my/lifeos-recover--render-overview snap))
    (let ((win (display-buffer-same-window ov-buf nil)))
      (when (window-live-p win)
        (select-window win))
      (set-buffer ov-buf))
    (when (my/lifeos-recover--separate-detail-window)
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (my/lifeos-recover--open-detail-buffer
         snap 'recommendation
         (lambda ()
           (my/lifeos-recover--render-item-detail
            snap 'recommendation rec
            (my/lifeos-recover-recommendation-source-id rec))))))
    snap))

;;; Embark integration (reusing existing `embark-org' conventions, Task 1.6)

(defun my/lifeos-recover--embark-target ()
  "Return a typed Embark target for Recover rows."
  (when (and (derived-mode-p 'my/lifeos-recover-mode 'my/lifeos-recover-detail-mode)
             (get-text-property (point) 'lifeos-recover-item-id))
    (let ((start (line-beginning-position))
          (end (line-end-position)))
      `(lifeos-recover-item ,(buffer-substring-no-properties start end)
                            ,start . ,end))))

(with-eval-after-load 'embark
  (defvar-keymap my/lifeos-recover-embark-map
    :doc "Actions for LifeOS Recover items."
    :parent embark-general-map
    "RET" #'my/lifeos-recover-inspect-at-point
    "x"   #'my/lifeos-recover-act-on-move
    "v"   #'my/lifeos-recover-visit-source
    "d"   #'my/lifeos-recover-resolve-decision
    "r"   #'my/lifeos-recover-refresh)
  (add-to-list 'embark-keymap-alist
               '(lifeos-recover-item my/lifeos-recover-embark-map))
  (add-to-list 'embark-target-finders #'my/lifeos-recover--embark-target))

(provide 'lifeos-recover)

;;; lifeos-recover.el ends here
