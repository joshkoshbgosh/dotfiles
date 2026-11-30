;; -*- lexical-binding: t -*-
;;; agents/infocast.el --- Emacs-native voice-narrated multi-modal learning studio

(let* ((ws (if (boundp 'my/current-workspace-dir)
               my/current-workspace-dir
             (expand-file-name "~/Work")))
       (ic-root (expand-file-name "infocast" ws))
       (ic-elisp (expand-file-name "elisp" ic-root)))
  (when (file-directory-p ic-elisp)
    (add-to-list 'load-path ic-elisp)
    (use-package infocast
      :straight nil
      :after effect-ui
      :commands (infocast
                 infocast-open
                 infocast-connect-daemon
                 infocast-stop
                 infocast-global-mode
                 infocast-mode-line-mode)
      :custom
      (infocast-package-root ic-root)
      :init
      ;; Register `infocast:' Org links as soon as Org loads
      (with-eval-after-load 'org
        (require 'infocast-org nil t)))))

(provide 'agents-infocast)
