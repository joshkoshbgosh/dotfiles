;; -*- lexical-binding: t -*-
;;; completion/marginalia.el --- annotated completion candidates

(use-package marginalia
  :after vertico
  :demand t
  :init
  ;; Give single-line annotations comfortable breathing room alongside the
  ;; companion full-docstring preview posframe.
  (setq marginalia-field-width 100)
  :config
  (marginalia-mode 1))
