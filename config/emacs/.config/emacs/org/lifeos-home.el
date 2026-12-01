;; -*- lexical-binding: t -*-
;;; org/lifeos-home.el --- Focused @effect/ui-emacs LifeOS Home & Progressive Clarity Dashboard

;;; Commentary:
;; Replaces the blank `*scratch*' startup experience and overwhelming multi-table
;; initial view with a calm, low-cognitive-load `@effect/ui-emacs' Home Dashboard
;; (`*LifeOS Home*') backed by `~/Work/lifeos-ui':
;; - Zone 1: Live Clarity Bar + Session Clarity Delta (+X% clarity as you groom!)
;; - Zone 2: 3 calm modes (`1: Start Here', `2: Groom (+Clarity)', `3: All & Tools')
;; - All Org mutations write back authoritatively through `lifeos-vui-store.el'
;;   and `lifeos-vui-hud.el' via 8 narrow capability-scoped RPCs (zero `eval').

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)

(declare-function effect-ui-commands-register "effect-ui-commands")
(declare-function effect-ui-protocol-send-cmd-result "effect-ui-protocol")
(declare-function effect-ui-protocol-send-cmd-error "effect-ui-protocol")
(declare-function effect-ui-start-process "effect-ui")
(declare-function effect-ui-stop "effect-ui")
(declare-function effect-ui-connection-process "effect-ui-protocol")
(declare-function my/lifeos-vui-store-rows "lifeos-vui-store")
(declare-function my/lifeos-vui-store-quick-dump "lifeos-vui-store")
(declare-function my/lifeos-vui-store-set-cell "lifeos-vui-store")
(declare-function my/lifeos-vui-store-goto-node "lifeos-vui-store")
(declare-function my/lifeos-hud-clarity-metrics "lifeos-vui-hud")
(declare-function my/lifeos-hud-focus-snapshot "lifeos-vui-hud")
(declare-function my/lifeos-hud-self-care-summary "lifeos-vui-hud")
(declare-function my/lifeos-hud-log-meal "lifeos-vui-hud")
(declare-function my/lifeos-hud-log-break "lifeos-vui-hud")
(declare-function my/lifeos-hud-set-energy "lifeos-vui-hud")
(declare-function my/lifeos-command-center "lifeos-views")
(declare-function my/lifeos-replan-from-now "lifeos-replan")
(declare-function my/friction-attention-available-p "agents-friction-log")
(declare-function my/friction-digest-summary "agents-friction-log")
(declare-function my/friction-morning-digest "agents-friction-log")
(declare-function my/friction-capture "agents-friction-log")
(declare-function org-timegrid-week "org-timegrid")
(declare-function org-clock-in "org-clock")
(declare-function org-clock-out "org-clock")
(declare-function infocast "infocast")
(declare-function review-workbench "review-workbench")

(defcustom my/lifeos-home-package-root
  (let ((ws (if (boundp 'my/current-workspace-dir)
                my/current-workspace-dir
              (expand-file-name "~/Work"))))
    (expand-file-name "lifeos-ui" ws))
  "Root directory of the `@effect/ui-emacs' `lifeos-ui' package."
  :type 'directory
  :group 'my/lifeos)

(defcustom my/lifeos-home-node-command '("node")
  "Node command prefix used to launch `lifeos-ui/src/Daemon.ts'."
  :type '(repeat string)
  :group 'my/lifeos)

(defcustom my/lifeos-home-open-on-startup t
  "When non-nil, open `*LifeOS Home*' on clean interactive Emacs startup."
  :type 'boolean
  :group 'my/lifeos)

(defvar my/lifeos-home--connection nil
  "Active `effect-ui-connection' for `*LifeOS Home*', if running.")

(defun my/lifeos-home--rhythm-file ()
  "Return durable path to daily Fuel & Rhythm pillar state JSON (outside Org vault)."
  (expand-file-name
   "rhythm.json"
   (expand-file-name
    "lifeos"
    (or (getenv "XDG_STATE_HOME")
        (expand-file-name "~/.local/state")))))

(defun my/lifeos-home--read-rhythm ()
  "Read today's rhythm pillar timestamps alist from `rhythm.json'."
  (let ((file (my/lifeos-home--rhythm-file))
        (today (format-time-string "%Y-%m-%d")))
    (if (not (file-exists-p file))
        `((date . ,today))
      (let ((parsed (ignore-errors
                      (with-temp-buffer
                        (insert-file-contents file)
                        (json-parse-buffer :object-type 'alist)))))
        (if (equal (alist-get 'date parsed) today)
            parsed
          `((date . ,today)))))))

(defun my/lifeos-home--log-rhythm-pillar (kind)
  "Record timestamp for daily Fuel & Rhythm pillar KIND (`food', `water', etc.)."
  (let* ((file (my/lifeos-home--rhythm-file))
         (cur (my/lifeos-home--read-rhythm))
         (key (intern kind))
         (now-epoch (floor (float-time)))
         (updated (cons (cons key now-epoch)
                        (assq-delete-all key (copy-alist cur)))))
    (make-directory (file-name-directory file) t)
    (with-temp-file file
      (insert (json-encode updated) "\n"))
    updated))

(defun my/lifeos-home--rhythm-vector ()
  "Build JSON vector of first-class Fuel & Rhythm pillar objects."
  (let ((data (my/lifeos-home--read-rhythm))
        (now-epoch (floor (float-time)))
        (specs '(("food" . "Food")
                 ("water" . "Water")
                 ("meditation" . "Meditation")
                 ("music" . "Music")
                 ("sleep" . "Sleep"))))
    (vconcat
     (mapcar
      (lambda (pair)
        (let* ((k (car pair))
               (label (cdr pair))
               (ts (alist-get (intern k) data))
               (mins (and (numberp ts) (max 0 (/ (- now-epoch ts) 60)))))
          `((key . ,k)
            (label . ,label)
            (doneToday . ,(if (numberp ts) t :false))
            (minutesSince . ,(or mins :null))
            (summary . ,(if mins (format "%dm ago" mins) "not logged")))))
      specs))))

(defun my/lifeos-home--missing-fields (row)
  "Return vector of human-readable missing grooming fields for task ROW."
  (let ((missing nil))
    (unless (or (plist-get row :effort) (plist-get row :remaining))
      (push "EFFORT" missing))
    (unless (plist-get row :deadline)
      (push "DEADLINE" missing))
    (unless (plist-get row :work_mode)
      (push "WORK_MODE" missing))
    (when (and (plist-get row :needs-grooming-p) (null missing))
      (push "CLARIFY" missing))
    (vconcat (nreverse missing))))

(defun my/lifeos-home--str-or-null (val)
  "Coerce VAL to a non-empty JSON string or `:null'."
  (cond
   ((null val) :null)
   ((stringp val) (if (string-empty-p (string-trim val)) :null val))
   (t (let ((s (format "%s" val)))
        (if (string-empty-p (string-trim s)) :null s)))))

(defun my/lifeos-home--duration-or-null (val)
  "Coerce duration VAL (minutes integer or string) to a readable string or `:null'."
  (cond
   ((null val) :null)
   ((numberp val)
    (let ((mins (max 0 (round val))))
      (if (= mins 0)
          :null
        (let ((h (/ mins 60))
              (m (% mins 60)))
          (cond ((= h 0) (format "%dm" m))
                ((= m 0) (format "%dh" h))
                (t (format "%dh%dm" h m)))))))
   ((stringp val) (if (string-empty-p (string-trim val)) :null val))
   (t (my/lifeos-home--str-or-null val))))

(defun my/lifeos-home--row-to-alist (row)
  "Convert a `lifeos-vui-store' task plist ROW to a JSON-encodable alist."
  `((id . ,(format "%s" (or (plist-get row :id) "")))
    (title . ,(format "%s" (or (plist-get row :title) "(untitled)")))
    (todo . ,(format "%s" (or (plist-get row :todo) "TODO")))
    (project . ,(my/lifeos-home--str-or-null (plist-get row :project)))
    (deadline . ,(my/lifeos-home--str-or-null (plist-get row :deadline)))
    (effort . ,(my/lifeos-home--duration-or-null (plist-get row :effort)))
    (remaining . ,(my/lifeos-home--duration-or-null (plist-get row :remaining)))
    (workMode . ,(my/lifeos-home--str-or-null (plist-get row :work_mode)))
    (needsGrooming . ,(if (plist-get row :needs-grooming-p) t :false))
    (missingFields . ,(my/lifeos-home--missing-fields row))))

(defun my/lifeos-home--project-to-alist (row)
  "Convert a project row plist ROW into a JSON-encodable alist."
  `((id . ,(format "%s" (or (plist-get row :id) "")))
    (title . ,(format "%s" (or (plist-get row :title) "(untitled)")))
    (todo . ,(format "%s" (or (plist-get row :todo) "TODO")))
    (deadline . ,(my/lifeos-home--str-or-null (plist-get row :deadline)))
    (feasibility . ,(format "%s" (or (plist-get row :feasibility) "UNKNOWN")))
    (definition . ,(format "%s" (or (plist-get row :definition) "UNKNOWN")))
    (leftMinutes . ,(if (numberp (plist-get row :left)) (plist-get row :left) 0))))

(defun my/lifeos-home--spec-to-alist (row)
  "Convert a Spec Kit row plist ROW into a JSON-encodable alist."
  `((id . ,(format "%s" (or (plist-get row :id) (plist-get row :feature) "")))
    (title . ,(format "%s" (or (plist-get row :title) (plist-get row :feature) "(spec)")))
    (repo . ,(format "%s" (or (plist-get row :repo) "")))
    (stage . ,(format "%s" (or (plist-get row :stage) "spec")))
    (progress . ,(format "%s" (or (plist-get row :progress) "")))))

(defun my/lifeos-home--agent-to-alist (row)
  "Convert an active agent delegation row plist ROW into a JSON-encodable alist."
  `((id . ,(format "%s" (or (plist-get row :id) "")))
    (title . ,(format "%s" (or (plist-get row :title) "(agent)")))
    (status . ,(format "%s" (or (plist-get row :status) "active")))
    (branch . ,(my/lifeos-home--str-or-null (plist-get row :branch)))))

(defun my/lifeos-home--build-snapshot ()
  "Collect a live JSON-encodable snapshot from authoritative LifeOS stores."
  (let* ((task-rows (if (fboundp 'my/lifeos-vui-store-rows)
                        (ignore-errors (my/lifeos-vui-store-rows 'tasks))
                      nil))
         (proj-rows (if (fboundp 'my/lifeos-vui-store-rows)
                        (ignore-errors (my/lifeos-vui-store-rows 'projects))
                      nil))
         (spec-rows (if (fboundp 'my/lifeos-vui-store-rows)
                        (ignore-errors (my/lifeos-vui-store-rows 'specs))
                      nil))
         (agent-rows (if (fboundp 'my/lifeos-vui-store-rows)
                         (ignore-errors (my/lifeos-vui-store-rows 'agents))
                       nil))
         (active-rows
          (seq-filter
           (lambda (r)
             (not (member (upcase (format "%s" (or (plist-get r :todo) "")))
                          '("DONE" "CANCELLED" "SOMEDAY"))))
           task-rows))
         (clarity (if (fboundp 'my/lifeos-hud-clarity-metrics)
                      (my/lifeos-hud-clarity-metrics task-rows proj-rows)
                    (let* ((tot (length active-rows))
                           (ungr (cl-count-if (lambda (r) (plist-get r :needs-grooming-p)) active-rows))
                           (gr (- tot ungr))
                           (pct (if (> tot 0) (round (* 100.0 (/ (float gr) tot))) 100)))
                      (list :total-items tot :groomed-items gr :ungroomed-items ungr
                            :clarity-pct pct :solver-status "UNKNOWN" :remaining-minutes 0))))
         (focus (if (fboundp 'my/lifeos-hud-focus-snapshot)
                    (my/lifeos-hud-focus-snapshot)
                  (list :active nil :time-str (format-time-string "%a %b %d · %H:%M"))))
         (care-summary (if (fboundp 'my/lifeos-hud-self-care-summary)
                           (or (ignore-errors (my/lifeos-hud-self-care-summary)) "No check-ins yet")
                         "No check-ins yet"))
         (attn-ok (if (fboundp 'my/friction-attention-available-p)
                      (my/friction-attention-available-p)
                    t))
         (digest-str (and (fboundp 'my/friction-digest-summary)
                          (my/friction-digest-summary)))
         (groom-rows (seq-filter (lambda (r) (plist-get r :needs-grooming-p)) active-rows))
         (ready-rows (seq-filter (lambda (r) (not (plist-get r :needs-grooming-p))) active-rows))
         (next-row (or (seq-find (lambda (r) (string-equal (upcase (format "%s" (or (plist-get r :todo) ""))) "NEXT"))
                                 ready-rows)
                       (car ready-rows)))
         (upcoming-rows (seq-take (append (when next-row (list next-row))
                                          (cl-remove next-row ready-rows :test #'eq)
                                          groom-rows)
                                  3)))
    `((fetchedAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
      (clarity . ((totalItems . ,(if (numberp (plist-get clarity :total-items)) (plist-get clarity :total-items) 0))
                  (groomedItems . ,(if (numberp (plist-get clarity :groomed-items)) (plist-get clarity :groomed-items) 0))
                  (ungroomedItems . ,(if (numberp (plist-get clarity :ungroomed-items)) (plist-get clarity :ungroomed-items) 0))
                  (clarityPct . ,(if (numberp (plist-get clarity :clarity-pct)) (plist-get clarity :clarity-pct) 100))
                  (solverStatus . ,(format "%s" (or (plist-get clarity :solver-status) "UNKNOWN")))
                  (remainingMinutes . ,(if (numberp (plist-get clarity :remaining-minutes)) (plist-get clarity :remaining-minutes) 0))))
      (focus . ((active . ,(if (plist-get focus :active) t :false))
                (timeStr . ,(format "%s" (or (plist-get focus :time-str) "")))
                (heading . ,(my/lifeos-home--str-or-null (plist-get focus :heading)))
                (elapsedMinutes . ,(if (numberp (plist-get focus :elapsed-minutes)) (plist-get focus :elapsed-minutes) 0))
                (estimateMinutes . ,(if (numberp (plist-get focus :estimate-minutes)) (plist-get focus :estimate-minutes) :null))
                (remainingMinutes . ,(if (numberp (plist-get focus :remaining-minutes)) (plist-get focus :remaining-minutes) :null))))
      (selfCareSummary . ,(format "%s" (or care-summary "No check-ins yet")))
      (rhythm . ,(my/lifeos-home--rhythm-vector))
      (attentionAvailable . ,(if attn-ok t :false))
      (morningDigestSummary . ,(my/lifeos-home--str-or-null digest-str))
      (nextAction . ,(if next-row (my/lifeos-home--row-to-alist next-row) :null))
      (upcoming . ,(vconcat (mapcar #'my/lifeos-home--row-to-alist upcoming-rows)))
      (groomQueue . ,(vconcat (mapcar #'my/lifeos-home--row-to-alist groom-rows)))
      (allActive . ,(vconcat (mapcar #'my/lifeos-home--row-to-alist active-rows)))
      (projects . ,(vconcat (mapcar #'my/lifeos-home--project-to-alist proj-rows)))
      (specs . ,(vconcat (mapcar #'my/lifeos-home--spec-to-alist spec-rows)))
      (agents . ,(vconcat (mapcar #'my/lifeos-home--agent-to-alist agent-rows))))))

(defun my/lifeos-home--find-row-by-id (id)
  "Find live task row plist matching ID."
  (when (fboundp 'my/lifeos-vui-store-rows)
    (seq-find (lambda (r) (equal (format "%s" (plist-get r :id)) id))
              (my/lifeos-vui-store-rows 'tasks))))

(defun my/lifeos-home--groom-field (id field value)
  "Authoritatively update FIELD to VALUE on Org task ID via `lifeos-vui-store'."
  (let ((row (my/lifeos-home--find-row-by-id id))
        (col-sym (pcase field
                   ("effort" 'effort)
                   ("deadline" 'deadline)
                   ("work_mode" 'work_mode)
                   ("todo" 'todo)
                   (_ (intern field)))))
    (unless row
      (error "Task %s not found in LifeOS store" id))
    (if (fboundp 'my/lifeos-vui-store-set-cell)
        (my/lifeos-vui-store-set-cell row col-sym value)
      (error "`my/lifeos-vui-store-set-cell' is unavailable")))
  (my/lifeos-home--build-snapshot))

(defun my/lifeos-home--safe-rpc (conn req-id fn)
  "Invoke FN and send result to CONN for REQ-ID, catching Elisp errors cleanly."
  (condition-case err
      (effect-ui-protocol-send-cmd-result conn req-id (funcall fn))
    (error
     (effect-ui-protocol-send-cmd-error
      conn req-id "LIFEOS_RPC_ERROR" (error-message-string err)))))

(defun my/lifeos-home-register-handlers ()
  "Register the 9 capability-scoped `lifeos.*' RPC handlers on `effect-ui-commands'."
  (require 'effect-ui-commands)
  (require 'effect-ui-protocol)

  (effect-ui-commands-register
   "lifeos.getSnapshot"
   (lambda (conn req-id _mount-id _args)
     (my/lifeos-home--safe-rpc conn req-id #'my/lifeos-home--build-snapshot)))

  (effect-ui-commands-register
   "lifeos.groomField"
   (lambda (conn req-id _mount-id args)
     (my/lifeos-home--safe-rpc
      conn req-id
      (lambda ()
        (my/lifeos-home--groom-field
         (alist-get 'id args)
         (alist-get 'field args)
         (alist-get 'value args))))))

  (effect-ui-commands-register
   "lifeos.quickDump"
   (lambda (conn req-id _mount-id args)
     (my/lifeos-home--safe-rpc
      conn req-id
      (lambda ()
        (let ((text (alist-get 'text args)))
          (when (and (stringp text) (not (string-blank-p text))
                     (fboundp 'my/lifeos-vui-store-quick-dump))
            (my/lifeos-vui-store-quick-dump text nil nil)))
        (my/lifeos-home--build-snapshot)))))

  (effect-ui-commands-register
   "lifeos.clockIn"
   (lambda (conn req-id _mount-id args)
     (when-let* ((row (my/lifeos-home--find-row-by-id (alist-get 'id args))))
       (when (and (fboundp 'my/lifeos-vui-store-goto-node) (fboundp 'org-clock-in))
         (save-window-excursion
           (my/lifeos-vui-store-goto-node row)
           (org-clock-in))))
     (effect-ui-protocol-send-cmd-result conn req-id (my/lifeos-home--build-snapshot))))

  (effect-ui-commands-register
   "lifeos.clockOut"
   (lambda (conn req-id _mount-id _args)
     (when (and (fboundp 'org-clocking-p) (org-clocking-p) (fboundp 'org-clock-out))
       (org-clock-out))
     (effect-ui-protocol-send-cmd-result conn req-id (my/lifeos-home--build-snapshot))))

  (effect-ui-commands-register
   "lifeos.openNode"
   (lambda (conn req-id _mount-id args)
     (when-let* ((row (my/lifeos-home--find-row-by-id (alist-get 'id args))))
       (when (fboundp 'my/lifeos-vui-store-goto-node)
         (my/lifeos-vui-store-goto-node row)))
     (effect-ui-protocol-send-cmd-result conn req-id t)))

  (effect-ui-commands-register
   "lifeos.logCare"
   (lambda (conn req-id _mount-id args)
     (let ((kind (or (alist-get 'kind args) "")))
       (when (member kind '("food" "water" "meditation" "music" "sleep"))
         (my/lifeos-home--log-rhythm-pillar kind))
       (pcase kind
         ("food" (when (fboundp 'my/lifeos-hud-log-meal) (my/lifeos-hud-log-meal)))
         ("water" (when (fboundp 'my/lifeos-hud-log-break) (my/lifeos-hud-log-break)))
         ("meditation" (when (fboundp 'my/lifeos-hud-log-break) (my/lifeos-hud-log-break)))
         ("energy" (when (fboundp 'my/lifeos-hud-set-energy)
                     (run-at-time 0 nil #'my/lifeos-hud-set-energy)))))
     (effect-ui-protocol-send-cmd-result conn req-id (my/lifeos-home--build-snapshot))))

  (effect-ui-commands-register
   "lifeos.askAdvisorAgent"
   (lambda (conn req-id _mount-id args)
     (let ((prompt (or (alist-get 'prompt args) "")))
       (if (and (fboundp 'agent-shell-buffers)
                (fboundp 'agent-shell-insert)
                (car (cl-remove-if-not #'buffer-live-p (agent-shell-buffers))))
           (let ((buf (car (cl-remove-if-not #'buffer-live-p (agent-shell-buffers)))))
             (with-current-buffer buf
               (agent-shell-insert :text prompt :submit t :no-focus t))
             (unless noninteractive (display-buffer buf)))
         (let ((buf (get-buffer-create "*LifeOS Advisor Prompt*")))
           (with-current-buffer buf
             (let ((inhibit-read-only t))
               (erase-buffer)
               (insert prompt)
               (goto-char (point-min))))
           (unless noninteractive (display-buffer buf)))))
     (effect-ui-protocol-send-cmd-result conn req-id t)))

  (effect-ui-commands-register
   "lifeos.openTool"
   (lambda (conn req-id _mount-id args)
     (pcase (alist-get 'tool args)
       ("week-timegrid" (when (fboundp 'org-timegrid-week) (org-timegrid-week)))
       ("gantt" (when (fboundp 'my/lifeos-hud-open-gantt-chart) (my/lifeos-hud-open-gantt-chart)))
       ("morning-digest" (when (fboundp 'my/friction-morning-digest) (my/friction-morning-digest)))
       ("friction-capture" (when (fboundp 'my/friction-capture)
                             (run-at-time 0 nil #'call-interactively #'my/friction-capture)))
       ("infocast" (when (fboundp 'infocast) (infocast)))
       ("review-workbench" (when (fboundp 'review-workbench) (review-workbench)))
       ("replan" (when (fboundp 'my/lifeos-replan-from-now) (my/lifeos-replan-from-now))))
     (effect-ui-protocol-send-cmd-result conn req-id t))))

(defun my/lifeos-home--resolve-node ()
  "Find `node' executable, checking `exec-path' and NVM installs."
  (or (executable-find "node")
      (car (last (sort (file-expand-wildcards
                        (expand-file-name "~/.config/nvm/versions/node/*/bin/node"))
                       #'string<)))
      "node"))

;;;###autoload
(defun my/lifeos-home (&optional initial-tab initial-sublens)
  "Open the `@effect/ui-emacs' `*LifeOS Home*' dashboard.
Optional INITIAL-TAB (`start', `groom', `ask', `all') and INITIAL-SUBLENS
(`tasks', `projects', `specs', `agents') select the starting lens."
  (interactive)
  (let ((entry (expand-file-name "src/Daemon.ts" my/lifeos-home-package-root)))
    (unless (and (require 'effect-ui nil t)
                 (fboundp 'effect-ui-commands-register)
                 (file-exists-p entry))
      (user-error "LifeOS Home unavailable (check `effect-ui' and %s)" entry))
    (my/lifeos-home-register-handlers)
    (when (and my/lifeos-home--connection
               (effect-ui-connection-process my/lifeos-home--connection)
               (process-live-p (effect-ui-connection-process my/lifeos-home--connection)))
      (if (fboundp 'effect-ui-stop)
          (effect-ui-stop my/lifeos-home--connection)
        (delete-process (effect-ui-connection-process my/lifeos-home--connection))))
    (let* ((default-directory my/lifeos-home-package-root)
           (process-environment
            (append
             (when initial-tab
               (list (format "LIFEOS_INITIAL_TAB=%s" initial-tab)))
             (when initial-sublens
               (list (format "LIFEOS_INITIAL_SUBLENS=%s" initial-sublens)))
             process-environment))
           (node-bin (if (equal my/lifeos-home-node-command '("node"))
                         (list (my/lifeos-home--resolve-node))
                       my/lifeos-home-node-command)))
      (setq my/lifeos-home--connection
            (effect-ui-start-process
             "lifeos-home"
             (append node-bin (list entry "--stdio")))))))

;; Replace blank `*scratch*' with `*LifeOS Home*' on clean interactive startup
;; (supports both standalone Emacs and `emacs-daemon' + `emacs-client' frames).
(defun my/lifeos-home--ensure-home-buffer ()
  "Show `*LifeOS Home*' if already live, otherwise launch it."
  (if-let* ((buf (get-buffer "*LifeOS Home*")))
      (switch-to-buffer buf)
    (my/lifeos-home)))

(defun my/lifeos-home--startup-hook ()
  "Open `*LifeOS Home*' when Emacs starts interactively without file arguments."
  (let ((has-file-arg
         (seq-some (lambda (arg)
                     (and (not (string-prefix-p "-" arg))
                          (not (string-empty-p arg))))
                   (cdr command-line-args))))
    (when (and my/lifeos-home-open-on-startup
               (not noninteractive)
               (not has-file-arg)
               (string= (buffer-name) "*scratch*"))
      (run-with-idle-timer 0.4 nil #'my/lifeos-home--ensure-home-buffer))))

(defun my/lifeos-home--after-make-frame-hook ()
  "Switch new `emacsclient' frames off blank `*scratch*' onto `*LifeOS Home*'."
  (when (and my/lifeos-home-open-on-startup
             (not noninteractive)
             (string= (buffer-name) "*scratch*"))
    (run-with-idle-timer 0.2 nil #'my/lifeos-home--ensure-home-buffer)))

(add-hook 'emacs-startup-hook #'my/lifeos-home--startup-hook)
(add-hook 'server-after-make-frame-hook #'my/lifeos-home--after-make-frame-hook)

(provide 'lifeos-home)
;;; org/lifeos-home.el ends here
