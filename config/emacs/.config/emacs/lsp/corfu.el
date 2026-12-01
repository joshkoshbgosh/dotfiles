;; -*- lexical-binding: t -*-
;;; lsp/corfu.el — Corfu completion UI (non-intrusive RET)

(use-package corfu
  :demand t
  :init
  (setq corfu-auto t
        corfu-cycle t
        ;; Never pre-select the first candidate automatically, so typing or
        ;; pressing RET never accidentally accepts an unwanted completion.
        corfu-preselect 'prompt
        corfu-preview-current nil
        corfu-quit-no-match 'separator)
  :bind (:map corfu-map
              ;; Enter ALWAYS inserts a newline; accept intentionally with TAB.
              ("RET" . nil)
              ("<return>" . nil)
              ("TAB" . corfu-insert)
              ("<tab>" . corfu-insert)
              ("C-n" . corfu-next)
              ("C-p" . corfu-previous)
              ("C-g" . corfu-quit)
              ("<escape>" . corfu-quit))
  :config
  (global-corfu-mode 1))
