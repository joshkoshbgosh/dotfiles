;; -*- lexical-binding: t -*-
;;; custom/helpers.el — Cross-cutting custom helpers

(defun my/find-file-prompt ()
  "Find file, asking whether to open in a new window or current tab."
  (interactive)
  (let* ((file (read-file-name "Find file: "))
         (choice (read-char-choice "[w]indow / [t]ab: " '(?w ?t))))
    (pcase choice
      (?w (find-file-other-window file))
      (?t (find-file file)))))

(defun my/reload-config ()
  "Reload `init.el' and all Emacs config modules it includes."
  (interactive)
  (setq my/failed-modules nil)
  (let ((init (if (bound-and-true-p my/config-root)
                  (expand-file-name "init.el" my/config-root)
                (or user-init-file
                    (expand-file-name "init.el" user-emacs-directory)))))
    (load init nil nil t)
    (if my/failed-modules
        (message "Reloaded %s with %d failure(s): %s"
                 init (length my/failed-modules)
                 (mapconcat #'car (reverse my/failed-modules) ", "))
      (message "Reloaded Emacs config cleanly (%s)." init))))

