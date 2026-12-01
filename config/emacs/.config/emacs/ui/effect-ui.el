;; -*- lexical-binding: t -*-
;;; ui/effect-ui.el --- Emacs-native rendering backend & live playground for @effect/ui

;; Prefer the live local workspace checkout when present so local fixes
;; (`effect-ui-commands-register`, `effect-ui-input-field-map`, `effect-ui-stop')
;; always take precedence over any older `straight' cached clone.
(let* ((ws (if (boundp 'my/current-workspace-dir)
               my/current-workspace-dir
             (expand-file-name "~/Work")))
       (local-root (expand-file-name "effect-ui-emacs" ws))
       (local-elisp (expand-file-name "elisp" local-root)))
  (if (file-directory-p local-elisp)
      (progn
        (add-to-list 'load-path local-elisp)
        ;; On `M-x my/reload-config', refresh already-loaded local modules so
        ;; local fixes take effect without restarting the Emacs daemon.
        (when (featurep 'effect-ui)
          (dolist (mod '("effect-ui-protocol"
                         "effect-ui-layout"
                         "effect-ui-input"
                         "effect-ui-dom"
                         "effect-ui-commands"
                         "effect-ui"
                         "effect-ui-composer"
                         "effect-ui-board"))
            (let ((f (expand-file-name (concat mod ".el") local-elisp)))
              (when (file-exists-p f)
                (load f nil t t)))))
        (use-package effect-ui
          :straight nil
          :commands (effect-ui-mode
                     effect-ui-start-process
                     effect-ui-connect-socket
                     effect-ui-connect-daemon
                     effect-ui-stop)))
    (use-package effect-ui
      :straight (:host github
                 :repo "joshkoshbgosh/effect-ui-emacs"
                 :files ("elisp/*.el"))
      :commands (effect-ui-mode
                 effect-ui-start-process
                 effect-ui-connect-socket
                 effect-ui-connect-daemon
                 effect-ui-stop))))

(use-package effect-ui-playground
  :straight nil
  :commands (effect-ui-playground
             effect-ui-playground-restart
             effect-ui-playground-edit-story
             effect-ui-playground-stop)
  :custom
  (effect-ui-playground-root
   (expand-file-name "effect-ui-emacs" my/current-workspace-dir)))

(use-package effect-ui-composer
  :straight nil
  :commands (effect-ui-composer
             effect-ui-composer-open-sketch))

(use-package effect-ui-board
  :straight nil
  :commands (effect-ui-board))

(provide 'ui-effect-ui)
