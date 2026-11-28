;; -*- lexical-binding: t -*-
;;; projects/space-tree.el --- tree-shaped workspaces (#15)

;; Replaces persp-mode. Each space keeps its own window configuration; spaces
;; nest, so a top-level space per mental state/project and sub-spaces per task
;; work seamlessly.  There is no persistence: pair it with bookmark-view for
;; saved views, or use `my/lifeos-workspace-switch' (`C-c v') for LifeOS
;; mental-state workspaces.
;;
;; Commands are bound in keys/global.el (`C-c v', `C-c x', `C-c z').
;; The active workspace breadcrumb lives in the top `tab-bar' (configured in
;; `org/lifeos-workspaces.el'), not in the bottom modeline.

(use-package space-tree
  :straight (:host github :repo "chiply/space-tree")
  :demand t
  :init
  ;; First space is 1, not 0.
  (setq space-tree-start-at-0 nil)
  :config
  ;; Guard init so `M-x my/reload-config' never destroys active spaces.
  (unless space-tree-current-address
    (space-tree-init))
  ;; Name the default space "work" if unnamed so the breadcrumb is descriptive.
  (when (and space-tree-current-address
             (null (gethash space-tree-current-address space-tree-space-name-tbl)))
    (puthash space-tree-current-address "work" space-tree-space-name-tbl))
  ;; Remove any old space-tree lighter from `global-mode-string' (breadcrumb now
  ;; renders in the frame-wide top `tab-bar').
  (setq global-mode-string
        (cl-remove-if
         (lambda (item)
           (and (consp item)
                (eq (car item) :eval)
                (string-match-p "space-tree-modeline-lighter"
                                (prin1-to-string item))))
         global-mode-string))
  (force-mode-line-update t))
