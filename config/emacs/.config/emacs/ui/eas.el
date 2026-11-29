;; -*- lexical-binding: t -*-
;;; ui/eas.el --- Pure-Elisp interactive Vega-Lite 6 charting (eas.el)

(use-package eas
  :straight (:host github :repo "davidawad/eas.el")
  :commands (eas-render eas-open eas-render-to-buffer))

(provide 'ui-eas)
