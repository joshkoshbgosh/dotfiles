;; -*- lexical-binding: t -*-
;;; ui/vui.el --- Declarative live UI (vui.el) and inline SVG badges (svg-lib)

(use-package vui
  :straight (:host github :repo "d12frosted/vui.el")
  :commands (vui-mount vui-component vui-render))

(use-package svg-lib
  :straight (:host github :repo "rougier/svg-lib")
  :commands (svg-lib-tag svg-lib-progress-bar svg-lib-progress-pie svg-lib-icon))

;;; Shared LifeOS VUI faces (theme-adaptive, readable at large font scales)

(defgroup my/lifeos-vui nil
  "LifeOS declarative live UI preferences."
  :group 'my/lifeos
  :prefix "my/lifeos-vui-")

(defface my/lifeos-vui-title
  '((t :inherit bold :height 1.2))
  "Face for Command Center primary title."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-tab-active
  '((t :inherit highlight :weight bold :box (:line-width (-1 . -1))))
  "Face for the active lens/view tab."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-tab-inactive
  '((t :inherit shadow :box (:line-width (-1 . -1))))
  "Face for inactive lens/view tabs."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-chip
  '((t :inherit secondary-selection :box (:line-width (-1 . -1))))
  "Face for removable filter/sort chips."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-header
  '((t :inherit bold :underline t))
  "Face for table column headers."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-group-header
  '((t :inherit org-agenda-structure :weight bold))
  "Face for collapsible group rows with rollups."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-good
  '((t :inherit success :weight bold))
  "Face for healthy / feasible / done indicators."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-warning
  '((t :inherit warning :weight bold))
  "Face for tight / needs-grooming / approaching-limit indicators."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-error
  '((t :inherit error :weight bold))
  "Face for infeasible / overdue / blocked / error indicators."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-muted
  '((t :inherit shadow))
  "Face for secondary metadata and empty states."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-focus-clock
  '((t :inherit bold :height 1.25))
  "Face for visually emphasized active focus clock and countdown."
  :group 'my/lifeos-vui)

(defface my/lifeos-vui-field
  '((t :inherit default :background "#323844" :foreground "#EAECEF" :box (:line-width (-1 . -1) :color "#5C6370")))
  "High-contrast face for Dump and Search input fields."
  :group 'my/lifeos-vui)

(provide 'ui-vui)
