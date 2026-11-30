;; -*- lexical-binding: t -*-
;;; ui/effect-ui.el --- Emacs-native rendering backend & live playground for @effect/ui

(use-package effect-ui
  :straight (:host github
             :repo "joshkoshbgosh/effect-ui-emacs"
             :files ("elisp/*.el"))
  :commands (effect-ui-mode
             effect-ui-start-process
             effect-ui-connect-socket
             effect-ui-connect-daemon))

(use-package effect-ui-playground
  :straight nil
  :commands (effect-ui-playground
             effect-ui-playground-restart
             effect-ui-playground-edit-story
             effect-ui-playground-stop)
  :custom
  (effect-ui-playground-root
   (expand-file-name "effect-ui-emacs" my/current-workspace-dir)))

(provide 'ui-effect-ui)
