;; -*- lexical-binding: t -*-
;;; core/startup-status.el --- Native-comp progress & startup notifications

(require 'cl-lib)
(require 'seq)

(defvar my/startup-status--pending nil
  "Notifications queued while no graphic frame is available.")

(defvar my/startup-status--flush-timer nil
  "Timer for flushing queued notifications after a graphic frame appears.")

(defvar my/native-comp-status--batch-active nil
  "Non-nil while an async native-compilation batch is in progress.")

(defvar my/native-comp-status--batch-done 0
  "Number of compilation units finished in the current batch.")

(defvar my/native-comp-status--warnings-start 1
  "Position in `*Warnings*' when the current native-comp batch started.")

(defvar my/native-comp-status--log-start 1
  "Position in `*Async-native-compile-log*' when the current batch started.")

(defvar my/native-comp-status--lighter ""
  "Modeline string showing active native compilation progress.")

(put 'my/native-comp-status--lighter 'risky-local-variable t)

(defun my/native-comp-status-open-log ()
  "Display `*Async-native-compile-log*' or `*Warnings*'."
  (interactive)
  (let ((buf (or (get-buffer "*Async-native-compile-log*")
                 (get-buffer "*Warnings*"))))
    (if buf
        (pop-to-buffer buf)
      (message "No native-comp log or warnings buffer yet."))))

(defvar my/native-comp-status--map
  (let ((map (make-sparse-keymap)))
    (define-key map [mode-line mouse-1] #'my/native-comp-status-open-log)
    map)
  "Keymap for clicking the native-comp modeline indicator.")

(defun my/startup-status--graphic-frame ()
  "Return a live visible graphic frame, or nil."
  (let ((cur (selected-frame)))
    (if (and (frame-live-p cur) (display-graphic-p cur) (frame-visible-p cur))
        cur
      (seq-find (lambda (f)
                  (and (frame-live-p f)
                       (display-graphic-p f)
                       (frame-visible-p f)))
                (frame-list)))))

(defun my/startup-status--show-now (spec)
  "Display notification SPEC via `knockknock-notify' on a graphic frame."
  (when-let* ((frame (my/startup-status--graphic-frame)))
    (when (require 'knockknock nil t)
      (ignore-errors
        (with-selected-frame frame
          (apply #'knockknock-notify spec))))))

(defun my/startup-status--flush ()
  "Display pending notifications once a graphic frame is ready."
  (setq my/startup-status--flush-timer nil)
  (when (and after-init-time
             my/startup-status--pending
             (my/startup-status--graphic-frame))
    ;; Show auto-dismissing notifications first so sticky errors stay visible last.
    (let* ((ordered (append
                     (seq-remove (lambda (s) (eql (plist-get s :duration) 0))
                                 my/startup-status--pending)
                     (seq-filter (lambda (s) (eql (plist-get s :duration) 0))
                                 my/startup-status--pending)))
           (next (car ordered))
           (rest (cdr ordered)))
      (setq my/startup-status--pending rest)
      (my/startup-status--show-now next)
      (when rest
        (let ((delay (max 4.0 (or (plist-get next :duration) 5))))
          (setq my/startup-status--flush-timer
                (run-with-timer delay nil #'my/startup-status--flush)))))))

(defun my/startup-status--schedule-flush (&rest _)
  "Schedule flushing pending notifications after frame setup settles."
  (when (and my/startup-status--pending
             (not (timerp my/startup-status--flush-timer)))
    (setq my/startup-status--flush-timer
          (run-with-timer 0.6 nil #'my/startup-status--flush))))

(cl-defun my/startup-status-notify (&key title message icon duration)
  "Echo TITLE/MESSAGE and show a `knockknock' popup (deferring in daemon mode)."
  (message "%s: %s" title message)
  (let ((spec (list :title title
                    :message message
                    :icon (or icon "nf-cod-info")
                    :duration (or duration 5))))
    (if (and after-init-time
             (not my/startup-status--pending)
             (my/startup-status--graphic-frame))
        (my/startup-status--show-now spec)
      (setq my/startup-status--pending
            (append my/startup-status--pending (list spec)))
      (my/startup-status--schedule-flush))))

(defun my/native-comp-status--counts ()
  "Return `(RUNNING . QUEUED)' counts for async native compilation."
  (let ((running (cond
                  ((fboundp 'comp-async-runnings)
                   (comp-async-runnings))
                  ((and (boundp 'comp-async-compilations)
                        (hash-table-p comp-async-compilations))
                   (hash-table-count comp-async-compilations))
                  (t 0)))
        (queued (if (and (boundp 'comp-files-queue)
                         (listp comp-files-queue))
                    (length comp-files-queue)
                  0)))
    (cons running queued)))

(defun my/native-comp-status--buffer-end (buffer-name)
  "Return `point-max' of BUFFER-NAME if it exists, otherwise 1."
  (if-let* ((buf (get-buffer buffer-name)))
      (with-current-buffer buf (point-max))
    1))

(defun my/native-comp-status--ensure-batch ()
  "Start tracking a native-comp batch if one is not already active."
  (unless my/native-comp-status--batch-active
    (setq my/native-comp-status--batch-active t
          my/native-comp-status--batch-done 0
          my/native-comp-status--warnings-start
          (my/native-comp-status--buffer-end "*Warnings*")
          my/native-comp-status--log-start
          (my/native-comp-status--buffer-end "*Async-native-compile-log*"))))

(defun my/native-comp-status--update-lighter ()
  "Refresh the native-comp modeline indicator."
  (let* ((counts (my/native-comp-status--counts))
         (running (car counts))
         (queued (cdr counts))
         (remaining (+ running queued))
         (done my/native-comp-status--batch-done)
         (total (+ done remaining)))
    (setq my/native-comp-status--lighter
          (if (and my/native-comp-status--batch-active (> remaining 0))
              (propertize
               (format " [comp %d/%d]" done total)
               'face 'warning
               'mouse-face 'mode-line-highlight
               'local-map my/native-comp-status--map
               'help-echo (format "Native-comp: %d done, %d running, %d queued (mouse-1: log)"
                                  done running queued))
            ""))
    (force-mode-line-update t)))

(defun my/native-comp-status--on-workers (&rest _)
  "Update batch state when async native-comp workers start."
  (let ((counts (my/native-comp-status--counts)))
    (when (> (+ (car counts) (cdr counts)) 0)
      (my/native-comp-status--ensure-batch)
      (my/native-comp-status--update-lighter))))

(defun my/native-comp-status--on-cu-done (_file)
  "Record completion of one native compilation unit."
  (my/native-comp-status--ensure-batch)
  (setq my/native-comp-status--batch-done (1+ my/native-comp-status--batch-done))
  (my/native-comp-status--update-lighter))

(defun my/native-comp-status--count-matches (buffer-name start-pos regexp)
  "Count lines matching REGEXP in BUFFER-NAME from START-POS to `point-max'."
  (if-let* ((buf (get-buffer buffer-name)))
      (with-current-buffer buf
        (save-excursion
          (let ((count 0))
            (goto-char (min start-pos (point-max)))
            (while (re-search-forward regexp nil t)
              (setq count (1+ count)))
            count)))
    0))

(defun my/native-comp-status--on-all-done ()
  "Clear modeline progress and notify with native-comp batch summary."
  (when my/native-comp-status--batch-active
    (let* ((done my/native-comp-status--batch-done)
           (log-errors (my/native-comp-status--count-matches
                        "*Async-native-compile-log*"
                        my/native-comp-status--log-start
                        "\\(?:Error:\\|Compilation failed\\)"))
           (warn-errors (my/native-comp-status--count-matches
                         "*Warnings*"
                         my/native-comp-status--warnings-start
                         "^Error (\\(?:comp\\|native-compiler\\)):"))
           (errors (max log-errors warn-errors))
           (warnings (my/native-comp-status--count-matches
                      "*Warnings*"
                      my/native-comp-status--warnings-start
                      "^Warning (\\(?:comp\\|native-compiler\\)):")))
      (setq my/native-comp-status--batch-active nil
            my/native-comp-status--batch-done 0
            my/native-comp-status--lighter "")
      (force-mode-line-update t)
      (when (or (> done 0) (> errors 0))
        (cond
         ((> errors 0)
          (my/startup-status-notify
           :title "Native-comp failed"
           :message (format "%d compiled, %d error(s) — check *Warnings* / *Async-native-compile-log*"
                            done errors)
           :icon "nf-cod-error"
           :duration 0))
         ((> warnings 0)
          (my/startup-status-notify
           :title "Native-comp complete"
           :message (format "%d file(s) compiled (%d warning(s) in *Warnings*)"
                            done warnings)
           :icon "nf-cod-warning"
           :duration 6))
         (t
          (my/startup-status-notify
           :title "Native-comp complete"
           :message (format "%d file(s) compiled cleanly" done)
           :icon "nf-cod-check"
           :duration 5)))))))

(defun my/startup-status--report-failed-modules ()
  "Surface any `my/failed-modules' via `knockknock' on startup."
  (when (bound-and-true-p my/failed-modules)
    (let ((failed (reverse my/failed-modules)))
      (my/startup-status-notify
       :title (format "Emacs startup: %d module(s) failed" (length failed))
       :message (mapconcat #'car failed ", ")
       :icon "nf-cod-error"
       :duration 0))))

(defun my/native-comp-status ()
  "Display current async native compilation status in the echo area."
  (interactive)
  (let* ((counts (my/native-comp-status--counts))
         (running (car counts))
         (queued (cdr counts)))
    (if (> (+ running queued) 0)
        (message "Native-comp active: %d done, %d running, %d queued"
                 my/native-comp-status--batch-done running queued)
      (message "Native-comp idle"))))

;; Show the lighter via `global-mode-string' (rendered by doom-modeline's `misc-info').
(or global-mode-string (setq global-mode-string '("")))
(unless (memq 'my/native-comp-status--lighter global-mode-string)
  (setq global-mode-string
        (append global-mode-string '(my/native-comp-status--lighter))))

;; Hook into native compilation lifecycle (`add-hook' works before `comp-run' loads).
(when (featurep 'native-compile)
  (add-hook 'native-comp-async-cu-done-functions #'my/native-comp-status--on-cu-done)
  (add-hook 'native-comp-async-all-done-hook #'my/native-comp-status--on-all-done))

(dolist (feat '(comp-run comp))
  (with-eval-after-load feat
    (when (fboundp 'comp-run-async-workers)
      (advice-add 'comp-run-async-workers :after #'my/native-comp-status--on-workers))))

;; Flush queued daemon notifications on frame creation and report init failures.
(add-hook 'server-after-make-frame-hook #'my/startup-status--schedule-flush)
(add-hook 'window-setup-hook #'my/startup-status--schedule-flush)
(add-hook 'emacs-startup-hook #'my/startup-status--report-failed-modules 95)

;; Catch compilation jobs already queued during early init / straight bootstrap.
(my/native-comp-status--on-workers)

(provide 'my-startup-status)
;;; startup-status.el ends here
