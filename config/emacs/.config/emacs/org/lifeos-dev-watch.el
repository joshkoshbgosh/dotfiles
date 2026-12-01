;; -*- lexical-binding: t -*-
;;; org/lifeos-dev-watch.el --- Live hot-reload watcher & capability-scoped bridge

;; Minimal Emacs host adapter for zero-friction live iteration:
;; 1. `my/lifeos-dev-watch-mode': uses built-in `filenotify' to auto-load local
;;    Elisp edits and auto-remount `*LifeOS Home*' when `~/Work/lifeos-ui/src'
;;    changes (only when `*LifeOS Home*' is already open, never intrusively).
;; 2. `my/live-bridge-*': narrow, capability-scoped JSON endpoints invoked by
;;    the Effect v4 `emacs-live' MCP server via `emacsclient' (never generic eval).

(require 'cl-lib)
(require 'filenotify)
(require 'json)
(require 'seq)

(defgroup lifeos-dev-watch nil
  "Live hot-reload watcher and capability-scoped agent bridge."
  :group 'applications)

(defcustom my/lifeos-dev-watch-debounce 0.25
  "Seconds to debounce file-change notifications before reloading."
  :type 'number
  :group 'lifeos-dev-watch)

(defcustom my/lifeos-dev-watch-roots
  (list
   (cons 'ts (expand-file-name "~/Work/lifeos-ui/src"))
   (cons 'el-effect-ui (expand-file-name "~/Work/effect-ui-emacs/elisp"))
   (cons 'el-lifeos (expand-file-name "~/Work/dotfiles/config/emacs/.config/emacs/org")))
  "Alist of `(KIND . DIRECTORY)' watched by `my/lifeos-dev-watch-mode'."
  :type '(alist :key-type symbol :value-type directory)
  :group 'lifeos-dev-watch)

(defcustom my/live-bridge-allowed-elisp-roots
  (list
   (expand-file-name "~/Work/dotfiles/config/emacs/.config/emacs/")
   (expand-file-name "~/Work/effect-ui-emacs/elisp/")
   (expand-file-name "~/Work/infocast/elisp/")
   (expand-file-name "~/Work/review-workbench/elisp/"))
  "Directory prefixes allowed for `my/live-bridge-reload-module'."
  :type '(repeat directory)
  :group 'lifeos-dev-watch)

(defvar my/lifeos-dev-watch--descriptors nil
  "Active `filenotify' watch descriptors.")

(defvar my/lifeos-dev-watch--timer nil
  "Pending debounce timer for live hot-reload.")

(defvar my/lifeos-dev-watch--pending-elisp nil
  "Deduplicated list of changed `.el' files awaiting debounced reload.")

(defvar my/lifeos-dev-watch--pending-remount nil
  "Non-nil when a debounced `*LifeOS Home*' remount is queued.")

(defun my/lifeos-dev-watch--ignorable-file-p (file)
  "Return non-nil if FILE is a temp, lock, backup, or test file."
  (let ((base (file-name-nondirectory file)))
    (or (string-prefix-p "." base)
        (string-prefix-p "#" base)
        (string-suffix-p "~" base)
        (string-suffix-p "-test.el" base))))

(defun my/lifeos-dev-watch--relevant-file-p (kind file)
  "Return non-nil if FILE under watch KIND should trigger hot-reload."
  (and (stringp file)
       (file-regular-p file)
       (not (my/lifeos-dev-watch--ignorable-file-p file))
       (pcase kind
         ('ts (and (string-suffix-p ".ts" file)
                   (member (file-name-nondirectory file)
                           '("LifeOSHomeApp.ts" "Bridge.ts" "Schema.ts"
                             "DecisionAdvisor.ts" "Daemon.ts"))))
         ('el-effect-ui (string-suffix-p ".el" file))
         ('el-lifeos (and (string-suffix-p ".el" file)
                          (string-prefix-p "lifeos-" (file-name-nondirectory file))))
         (_ nil))))

(defun my/lifeos-dev-watch--flush ()
  "Apply queued `.el' reloads and remount `*LifeOS Home*' if it is live."
  (setq my/lifeos-dev-watch--timer nil)
  (let ((elisp-files (nreverse my/lifeos-dev-watch--pending-elisp))
        (need-remount my/lifeos-dev-watch--pending-remount)
        (reloaded nil))
    (setq my/lifeos-dev-watch--pending-elisp nil
          my/lifeos-dev-watch--pending-remount nil)
    (dolist (f elisp-files)
      (when (file-exists-p f)
        (condition-case err
            (progn
              (load f nil t t)
              (push (file-name-nondirectory f) reloaded))
          (error
           (message "lifeos-dev-watch: failed loading %s: %s"
                    f (error-message-string err))))))
    (when (and need-remount
               (get-buffer "*LifeOS Home*")
               (fboundp 'my/lifeos-home))
      (condition-case err
          (progn
            (my/lifeos-home)
            (message "lifeos-dev-watch: hot-reloaded *LifeOS Home*%s"
                     (if reloaded
                         (format " (+ %s)" (string-join (nreverse reloaded) ", "))
                       "")))
        (error
         (message "lifeos-dev-watch: remount failed: %s"
                  (error-message-string err)))))))

(defun my/lifeos-dev-watch--schedule (kind file)
  "Queue hot-reload work for KIND and FILE with debouncing."
  (when (my/lifeos-dev-watch--relevant-file-p kind file)
    (pcase kind
      ('ts
       (setq my/lifeos-dev-watch--pending-remount t))
      ((or 'el-effect-ui 'el-lifeos)
       (cl-pushnew file my/lifeos-dev-watch--pending-elisp :test #'string=)
       (setq my/lifeos-dev-watch--pending-remount t)))
    (when (timerp my/lifeos-dev-watch--timer)
      (cancel-timer my/lifeos-dev-watch--timer))
    (setq my/lifeos-dev-watch--timer
          (run-with-timer my/lifeos-dev-watch-debounce nil
                          #'my/lifeos-dev-watch--flush))))

(defun my/lifeos-dev-watch--stop-watches ()
  "Remove all active `filenotify' watches and cancel any pending timer."
  (when (timerp my/lifeos-dev-watch--timer)
    (cancel-timer my/lifeos-dev-watch--timer)
    (setq my/lifeos-dev-watch--timer nil))
  (dolist (desc my/lifeos-dev-watch--descriptors)
    (ignore-errors (file-notify-rm-watch desc)))
  (setq my/lifeos-dev-watch--descriptors nil
        my/lifeos-dev-watch--pending-elisp nil
        my/lifeos-dev-watch--pending-remount nil))

(defun my/lifeos-dev-watch--start-watches ()
  "Register `filenotify' watches for all existing directories in `my/lifeos-dev-watch-roots'."
  (my/lifeos-dev-watch--stop-watches)
  (dolist (entry my/lifeos-dev-watch-roots)
    (let ((kind (car entry))
          (dir (cdr entry)))
      (when (file-directory-p dir)
        (condition-case err
            (let ((desc (file-notify-add-watch
                         dir '(change)
                         (lambda (event)
                           (let ((action (nth 1 event))
                                 (file (nth 2 event)))
                             (when (memq action '(changed created renamed))
                               (my/lifeos-dev-watch--schedule kind file)))))))
              (push desc my/lifeos-dev-watch--descriptors))
          (error
           (message "lifeos-dev-watch: cannot watch %s: %s"
                    dir (error-message-string err))))))))

;;;###autoload
(define-minor-mode my/lifeos-dev-watch-mode
  "Automatically hot-reload local Elisp and `*LifeOS Home*' when source files change."
  :global t
  :lighter " LiveUI"
  (if my/lifeos-dev-watch-mode
      (my/lifeos-dev-watch--start-watches)
    (my/lifeos-dev-watch--stop-watches)))

;; -----------------------------------------------------------------------------
;; Capability-Scoped Live Bridge Endpoints (JSON over `emacsclient')
;; -----------------------------------------------------------------------------

(defun my/live-bridge--json (obj)
  "Encode OBJ with native `json-serialize' using `:null' and `:false'."
  (json-serialize obj :null-object :null :false-object :false))

(defun my/live-bridge--bool (val)
  "Convert Elisp VAL to native JSON boolean (`t' or `:false')."
  (if val t :false))

(defun my/live-bridge--allowed-module-p (path)
  "Return canonical absolute path if PATH is an `.el' file under an allowlisted root."
  (when (and (stringp path) (not (string-empty-p path)))
    (let* ((expanded (expand-file-name path))
           (resolved (if (file-exists-p expanded) (file-truename expanded) expanded)))
      (when (and (string-suffix-p ".el" resolved)
                 (seq-some (lambda (root)
                             (let ((r (file-name-as-directory
                                       (if (file-exists-p root)
                                           (file-truename root)
                                         (expand-file-name root)))))
                               (string-prefix-p r resolved)))
                           my/live-bridge-allowed-elisp-roots))
        resolved))))

(defun my/live-bridge-status ()
  "Return JSON status snapshot of the live Emacs session."
  (let* ((visible-bufs
          (delete-dups
           (mapcar (lambda (w) (buffer-name (window-buffer w)))
                   (window-list-1 nil nil t))))
         (lifeos-buf (get-buffer "*LifeOS Home*")))
    (my/live-bridge--json
     `((emacsVersion . ,emacs-version)
       (daemon . ,(my/live-bridge--bool (daemonp)))
       (frameCount . ,(length (frame-list)))
       (currentBuffer . ,(buffer-name (window-buffer (selected-window))))
       (visibleBuffers . ,(vconcat visible-bufs))
       (lifeosHomeOpen . ,(my/live-bridge--bool lifeos-buf))
       (devWatchEnabled . ,(my/live-bridge--bool my/lifeos-dev-watch-mode))
       (activeWatches . ,(length my/lifeos-dev-watch--descriptors))))))

(defun my/live-bridge-list-buffers ()
  "Return JSON list of live non-internal buffers and their major modes."
  (let ((rows
         (delq nil
               (mapcar (lambda (buf)
                         (let ((name (buffer-name buf)))
                           (unless (string-prefix-p " " name)
                             (with-current-buffer buf
                               `((name . ,name)
                                 (mode . ,(symbol-name major-mode))
                                 (size . ,(buffer-size))
                                 (visible . ,(my/live-bridge--bool
                                              (get-buffer-window buf t))))))))
                       (buffer-list)))))
    (my/live-bridge--json `((buffers . ,(vconcat rows))))))

(defun my/live-bridge-read-buffer (name &optional tail-lines max-chars)
  "Return JSON text snapshot of buffer NAME, optionally taking last TAIL-LINES."
  (let ((buf (get-buffer name))
        (cap (or max-chars 16000)))
    (if (not buf)
        (my/live-bridge--json
         `((exists . :false)
           (name . ,name)
           (mode . :null)
           (lineCount . 0)
           (truncated . :false)
           (content . "")))
      (with-current-buffer buf
        (let* ((total-lines (count-lines (point-min) (point-max)))
               (raw
                (save-restriction
                  (widen)
                  (if (and (integerp tail-lines) (> tail-lines 0))
                      (save-excursion
                        (goto-char (point-max))
                        (forward-line (- tail-lines))
                        (buffer-substring-no-properties (point) (point-max)))
                    (buffer-substring-no-properties (point-min) (point-max)))))
               (truncated (> (length raw) cap))
               (text (if truncated
                         (substring raw (- (length raw) cap))
                       raw)))
          (my/live-bridge--json
           `((exists . t)
             (name . ,(buffer-name buf))
             (mode . ,(symbol-name major-mode))
             (lineCount . ,total-lines)
             (truncated . ,(my/live-bridge--bool truncated))
             (content . ,text))))))))

(defun my/live-bridge-reload-module (path)
  "Reload an allowlisted Elisp module at PATH and return JSON status."
  (let ((resolved (my/live-bridge--allowed-module-p path)))
    (unless resolved
      (error "Module path %s is outside allowlisted Elisp roots" path))
    (unless (file-exists-p resolved)
      (error "Module file does not exist: %s" resolved))
    (load resolved nil t t)
    (my/live-bridge--json `((ok . t) (loaded . ,resolved)))))

(defun my/live-bridge-reload-config ()
  "Run `my/reload-config' and return JSON status including any failed modules."
  (if (fboundp 'my/reload-config)
      (progn
        (my/reload-config)
        (my/live-bridge--json
         `((ok . ,(my/live-bridge--bool (null my/failed-modules)))
           (failedModules . ,(vconcat (mapcar (lambda (pair)
                                                `((module . ,(car pair))
                                                  (error . ,(cdr pair))))
                                              (reverse my/failed-modules)))))))
    (error "`my/reload-config' is not defined")))

(defun my/live-bridge-remount-lifeos (&optional tab sublens)
  "Remount `*LifeOS Home*' with optional TAB and SUBLENS and return JSON status."
  (unless (fboundp 'my/lifeos-home)
    (error "`my/lifeos-home' is not loaded"))
  (my/lifeos-home (and (stringp tab) (not (string-empty-p tab)) tab)
                  (and (stringp sublens) (not (string-empty-p sublens)) sublens))
  (my/live-bridge--json
   `((ok . t)
     (buffer . "*LifeOS Home*")
     (tab . ,(or tab :null))
     (sublens . ,(or sublens :null)))))

;; Auto-enable in interactive sessions so edits hot-reload live without friction.
(unless noninteractive
  (my/lifeos-dev-watch-mode 1))

(provide 'lifeos-dev-watch)
;;; org/lifeos-dev-watch.el ends here
