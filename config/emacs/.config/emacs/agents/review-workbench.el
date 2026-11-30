;; -*- lexical-binding: t -*-
;;; agents/review-workbench.el --- Durable human-agent code review workbench

(let* ((ws (if (boundp 'my/current-workspace-dir)
               my/current-workspace-dir
             (expand-file-name "~/Work")))
       (rw-root (expand-file-name "review-workbench" ws))
       (rw-elisp (expand-file-name "elisp" rw-root)))
  (when (file-directory-p rw-elisp)
    (add-to-list 'load-path rw-elisp)
    (use-package review-workbench
      :straight nil
      :after effect-ui
      :commands (review-workbench
                 review-workbench-connect-daemon
                 review-workbench-stop)
      :custom
      (review-workbench-package-root rw-root))))

(provide 'agents-review-workbench)
