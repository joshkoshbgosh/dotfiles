;; -*- lexical-binding: t -*-
;;; keys/quick-bind.el --- Flow-preserving permanent keybinding from M-x / Embark

;;; Commentary:
;; Assign permanent global keybindings directly from `M-x' via Embark (`C-. K')
;; or `M-x my/quick-bind-command' without opening config files or breaking flow:
;; 1. Reads a key sequence via `read-key-sequence-vector'
;; 2. Warns and confirms before overriding an existing binding
;; 3. Activates the binding immediately in `global-map'
;; 4. Persists it cleanly to `keys/user-bindings.el' (loaded at startup)

;;; Code:

(require 'subr-x)

(defcustom my/quick-bind-file
  (expand-file-name "keys/user-bindings.el" user-emacs-directory)
  "Elisp file where permanent `my/quick-bind-command' bindings are persisted."
  :type 'file
  :group 'convenience)

(defun my/quick-bind--ensure-file (file)
  "Create FILE with a standard header if it does not exist yet."
  (unless (file-exists-p file)
    (make-directory (file-name-directory file) t)
    (with-temp-file file
      (insert ";; -*- lexical-binding: t -*-\n"
              ";;; keys/user-bindings.el --- User-assigned permanent keybindings\n"
              ";; Managed automatically by `my/quick-bind-command' (C-. K in M-x).\n\n"))))

(defun my/quick-bind--persist (key-desc command-sym &optional file)
  "Persist `(keymap-set global-map KEY-DESC #\\='COMMAND-SYM)' into FILE."
  (let* ((target (or file my/quick-bind-file))
         (pattern (format "^(keymap-set global-map %S .*$" key-desc))
         (line (format "(keymap-set global-map %S #'%s) ;; added %s"
                       key-desc
                       (symbol-name command-sym)
                       (format-time-string "%Y-%m-%d"))))
    (my/quick-bind--ensure-file target)
    (with-temp-buffer
      (insert-file-contents target)
      (goto-char (point-min))
      (if (re-search-forward pattern nil t)
          (replace-match line t t)
        (goto-char (point-max))
        (unless (or (bobp) (eq (char-before) ?\n))
          (insert "\n"))
        (insert line "\n"))
      (write-region (point-min) (point-max) target nil 'silent))))

(defun my/quick-bind--remove-persisted (key-desc &optional file)
  "Remove persisted entry for KEY-DESC from FILE, returning non-nil if removed."
  (let* ((target (or file my/quick-bind-file))
         (pattern (format "^(keymap-set global-map %S .*\n?" key-desc))
         (removed nil))
    (when (file-exists-p target)
      (with-temp-buffer
        (insert-file-contents target)
        (goto-char (point-min))
        (while (re-search-forward pattern nil t)
          (replace-match "" t t)
          (setq removed t))
        (when removed
          (write-region (point-min) (point-max) target nil 'silent))))
    removed))

;;;###autoload
(defun my/quick-bind-command (command &optional key-vec)
  "Bind COMMAND permanently in `global-map' without disrupting flow.
Designed to be invoked directly from Embark (`C-. K') on any `M-x' candidate."
  (interactive
   (list (intern (completing-read "Command to bind permanently: " obarray #'commandp t))))
  (let* ((sym (if (symbolp command) command (intern command)))
         (vec (or key-vec
                  (read-key-sequence-vector
                   (format "Bind `%s' permanently to key (C-g cancels): " sym))))
         (key-desc (key-description vec)))
    (when (member key-desc '("C-g" "ESC" "<escape>"))
      (user-error "Cancelled quick-bind"))
    (let ((existing (keymap-lookup global-map key-desc)))
      (when (and existing
                 (not (eq existing sym))
                 (not noninteractive)
                 (not (y-or-n-p (format "`%s' is currently bound to `%S'. Override? "
                                        key-desc existing))))
        (user-error "Kept existing binding `%s' -> `%S'" key-desc existing)))
    (keymap-set global-map key-desc sym)
    (my/quick-bind--persist key-desc sym)
    (message "Bound `%s' -> `%s' (active now & saved to keys/user-bindings.el)"
             key-desc sym)
    key-desc))

;;;###autoload
(defun my/quick-unbind-key (&optional key-vec)
  "Unbind KEY-VEC from `global-map' and remove it from `keys/user-bindings.el'."
  (interactive)
  (let* ((vec (or key-vec
                  (read-key-sequence-vector "Key sequence to unbind permanently: ")))
         (key-desc (key-description vec)))
    (keymap-unset global-map key-desc t)
    (my/quick-bind--remove-persisted key-desc)
    (message "Removed permanent binding for `%s'" key-desc)))

;; Load any previously persisted user bindings cleanly
(when (file-exists-p my/quick-bind-file)
  (load my/quick-bind-file t 'nomessage))

(provide 'keys-quick-bind)
;;; keys/quick-bind.el ends here
