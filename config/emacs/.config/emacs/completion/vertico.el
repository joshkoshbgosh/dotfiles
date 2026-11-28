;; -*- lexical-binding: t -*-
;;; completion/vertico.el --- vertical completion

(use-package vertico
  :demand t
  :bind (:map vertico-map
              ("M-d" . my/vertico-doc-preview-toggle)
              ("C-M-v" . my/vertico-doc-preview-scroll-up)
              ("C-M-S-v" . my/vertico-doc-preview-scroll-down)
              ("M-]" . my/vertico-doc-preview-scroll-up)
              ("M-[" . my/vertico-doc-preview-scroll-down))
  :config
  (vertico-mode 1))
