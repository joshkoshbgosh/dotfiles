;; -*- lexical-binding: t -*-
;;; org/lifeos-workspaces.el --- Mental-state space-tree workspaces & visual tree navigator

;;; Commentary:

;; Defines named `space-tree' workspaces corresponding to the distinct mental
;; states and planning modes of LifeOS, plus a visual tree navigator on `C-c v'
;; (`my/lifeos-workspace-switch') rendered inside `vertico-posframe':
;;
;;   (1)   work        Deep work & execution (preserves working buffers)
;;   (2)   recover     Overwhelmed / derailed: ONE MOVE + prep/leave + decisions
;;   (3)   agenda      Daily command board (org-other-agenda / native fallback)
;;   (4 1) plan        Weekly horizon: org-timegrid-week + Portfolio Review
;;   (4 2) plan/policy Weekly policy: planning.org + Portfolio Review
;;   (5)   groom       Clarify & repair: Needs Grooming (due-soon) + inbox.org
;;   (6)   reflect     Daily review & habits: today's daily note + habits.org
;;
;; Interaction model (`C-c v'):
;; - Shows the entire hierarchy in tree order (`├──' / `└──') with live buffer
;;   summaries and Orderless fuzzy filtering across names, paths, and buffers.
;; - Type a slash path like `writing' or `work/feature/tests' + RET to create
;;   new spaces at arbitrary depth without thinking about integer addresses.
;; - Press `M-RET' on any highlighted node to create a child space beneath it.
;; - Press `C-.' (Embark) on any node to create child/sibling, rename, delete,
;;   or reset a LifeOS workspace layout.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(declare-function space-tree-init "space-tree")
(declare-function space-tree-switch-or-create "space-tree")
(declare-function space-tree-delete-space "space-tree")
(declare-function space-tree--get "space-tree")
(declare-function space-tree--set "space-tree")
(declare-function space-tree--remove "space-tree")
(declare-function space-tree--save-wconf "space-tree")
(declare-function space-tree--space-exists-p "space-tree")
(declare-function space-tree--prefix-p "space-tree")
(declare-function space-tree--process-history "space-tree")
(declare-function vertico--candidate "vertico")
(declare-function my/lifeos-recover "lifeos-recover")
(declare-function my/lifeos-agenda "lifeos-agenda")
(declare-function my/lifeos-solver-show-portfolio-review "lifeos-solver")
(declare-function my/lifeos-needs-grooming "lifeos-planning")
(declare-function my/lifeos-command-center "lifeos-views")
(declare-function my/lifeos-views-open-groom "lifeos-views")
(declare-function my/org-open-today "org")
(declare-function org-timegrid-week "org-timegrid")

(defvar space-tree-tree)
(defvar space-tree-current-address)
(defvar space-tree-address-wconf-tbl)
(defvar space-tree-space-name-tbl)
(defvar space-tree-recent-space-list)
(defvar org-directory)
(defvar embark-keymap-alist)
(defvar embark-general-map)
(defvar embark-around-action-hooks)
(defvar embark-target-injection-hooks)

(defvar my/lifeos-workspace--embark-target nil
  "Rich Embark target string bound dynamically while a workspace action runs.")

(defcustom my/lifeos-workspace-split-width 130
  "Minimum frame width in columns for two-pane LifeOS workspace layouts.
Below this width (or when nil), multi-pane workspaces open their primary view
in a single pane and prepare the secondary buffer in the background."
  :type '(choice (const :tag "Always single pane" nil) integer)
  :group 'my/lifeos)

(defconst my/lifeos-workspace-parent-names
  '(((4) . "plan"))
  "Display names for parent container addresses in `space-tree'.")

(defconst my/lifeos-workspaces
  '((:id work
     :name "work"
     :label "work"
     :address (1)
     :description "Deep work & execution — untouched working buffers"
     :will-open "Current working buffers"
     :setup nil)
    (:id recover
     :name "recover"
     :label "recover"
     :address (2)
     :description "Overwhelmed / derailed — ONE MOVE, prep/leave, bounded decisions"
     :will-open "*LifeOS Recover*"
     :setup my/lifeos-workspace--setup-recover)
    (:id agenda
     :name "agenda"
     :label "agenda"
     :address (3)
     :description "Daily command board — routines, timeblocks, ready, exceptions, projects"
     :will-open "*Org Other Agenda* (Today board)"
     :setup my/lifeos-workspace--setup-agenda)
    (:id plan
     :name "plan"
     :label "week"
     :address (4 1)
     :description "Weekly horizon — org-timegrid week calendar + Portfolio Review"
     :will-open "org-timegrid-week + *LifeOS Portfolio Review*"
     :setup my/lifeos-workspace--setup-plan)
    (:id plan-policy
     :name "plan/policy"
     :label "policy"
     :address (4 2)
     :description "Weekly policy — planning.org (availability/intentions) + Portfolio Review"
     :will-open "planning.org + *LifeOS Portfolio Review*"
     :setup my/lifeos-workspace--setup-plan-policy)
    (:id groom
     :name "groom"
     :label "groom"
     :address (5)
     :description "Clarify & repair — Needs Grooming (due soon) + inbox.org"
     :will-open "*LifeOS Needs Grooming* + inbox.org"
     :setup my/lifeos-workspace--setup-groom)
    (:id reflect
     :name "reflect"
     :label "reflect"
     :address (6)
     :description "Daily review & reflection — today's daily note + habits.org"
     :will-open "daily/YYYY-MM-DD.org + habits.org"
     :setup my/lifeos-workspace--setup-reflect)
    (:id views
     :name "views"
     :label "views"
     :address (7)
     :description "Structured databases & lenses — vui.el Command Center (Tasks, Projects, Specs, Agents)"
     :will-open "*LifeOS Command Center*"
     :setup my/lifeos-workspace--setup-views))
  "Declarative registry of LifeOS mental-state `space-tree' workspaces.")

(defun my/lifeos-workspace--wide-p ()
  "Return non-nil when the current frame should use a two-pane workspace layout."
  (and (numberp my/lifeos-workspace-split-width)
       (>= (frame-width) my/lifeos-workspace-split-width)))

(defun my/lifeos-workspace--org-file (relative-name)
  "Return full path to RELATIVE-NAME inside `org-directory'."
  (expand-file-name
   relative-name
   (or (bound-and-true-p org-directory)
       (bound-and-true-p my/lifeos-dir)
       "~/Work/lifeos/")))

(defun my/lifeos-workspace--open-two-pane (left-fn right-fn)
  "Arrange LEFT-FN on the left and RIGHT-FN on the right when wide.
When narrow, run LEFT-FN in a single window and prepare RIGHT-FN without
stealing the frame layout."
  (delete-other-windows)
  (let ((left-win (selected-window)))
    (funcall left-fn)
    (if (my/lifeos-workspace--wide-p)
        (let ((right-win (split-window-right)))
          (select-window right-win)
          (ignore-errors (funcall right-fn))
          (select-window left-win))
      (save-window-excursion
        (ignore-errors (funcall right-fn))))))

;;; --- Role-based workspace layout builders ---

(defun my/lifeos-workspace--setup-recover ()
  "Populate the Recover workspace in a calm single pane."
  (delete-other-windows)
  (if (fboundp 'my/lifeos-recover)
      (my/lifeos-recover)
    (user-error "Recover module is not loaded")))

(defun my/lifeos-workspace--setup-agenda ()
  "Populate the Daily Command Board workspace."
  (delete-other-windows)
  (if (fboundp 'my/lifeos-agenda)
      (my/lifeos-agenda)
    (org-agenda nil "d")))

(defun my/lifeos-workspace--setup-plan ()
  "Populate the Weekly Horizon workspace: `org-timegrid-week' + Portfolio Review."
  (my/lifeos-workspace--open-two-pane
   (lambda ()
     (if (fboundp 'org-timegrid-week)
         (org-timegrid-week)
       (find-file (my/lifeos-workspace--org-file "planning.org"))))
   (lambda ()
     (if (fboundp 'my/lifeos-solver-show-portfolio-review)
         (my/lifeos-solver-show-portfolio-review)
       (find-file (my/lifeos-workspace--org-file "planning.org"))))))

(defun my/lifeos-workspace--setup-plan-policy ()
  "Populate the Weekly Policy workspace: `planning.org' + Portfolio Review."
  (my/lifeos-workspace--open-two-pane
   (lambda ()
     (find-file (my/lifeos-workspace--org-file "planning.org")))
   (lambda ()
     (when (fboundp 'my/lifeos-solver-show-portfolio-review)
       (my/lifeos-solver-show-portfolio-review)))))

(defun my/lifeos-workspace--setup-groom ()
  "Populate the Clarify & Groom workspace: live VUI Groom lens + `inbox.org'."
  (my/lifeos-workspace--open-two-pane
   (lambda ()
     (cond
      ((fboundp 'my/lifeos-views-open-groom)
       (my/lifeos-views-open-groom))
      ((fboundp 'my/lifeos-needs-grooming)
       (my/lifeos-needs-grooming 'due-soon))
      (t (find-file (my/lifeos-workspace--org-file "projects.org")))))
   (lambda ()
     (find-file (my/lifeos-workspace--org-file "inbox.org")))))

(defun my/lifeos-workspace--setup-views ()
  "Populate the Structured Views Command Center workspace."
  (delete-other-windows)
  (if (fboundp 'my/lifeos-command-center)
      (my/lifeos-command-center)
    (user-error "LifeOS VUI views module is not loaded")))

(defun my/lifeos-workspace-open-agent (slug &optional setup-fn)
  "Switch to or create `space-tree' workspace `work/agent/SLUG' and run SETUP-FN."
  (let ((addr (my/lifeos-workspace-create-by-path (format "work/agent/%s" slug))))
    (when (functionp setup-fn)
      (funcall setup-fn))
    addr))

(defun my/lifeos-workspace--setup-reflect ()
  "Populate the Reflection workspace: today's daily note + `habits.org'."
  (my/lifeos-workspace--open-two-pane
   (lambda ()
     (if (fboundp 'my/org-open-today)
         (my/org-open-today)
       (find-file (my/lifeos-workspace--org-file "journal.org"))))
   (lambda ()
     (find-file (my/lifeos-workspace--org-file "habits.org")))))

;;; --- Space-tree primitives & tree walker ---

(defun my/lifeos-workspace--ensure-space-tree ()
  "Ensure `space-tree' is loaded and initialized."
  (unless (require 'space-tree nil t)
    (user-error "space-tree is not available"))
  (unless space-tree-current-address
    (space-tree-init)))

(defun my/lifeos-workspace-spec (id-or-name)
  "Return the workspace plist matching symbol ID-OR-NAME or string name."
  (cl-find-if
   (lambda (spec)
     (or (eq (plist-get spec :id) id-or-name)
         (equal (plist-get spec :name) id-or-name)))
   my/lifeos-workspaces))

(defun my/lifeos-workspace--spec-by-address (address)
  "Return the LifeOS workspace plist registered at ADDRESS, or nil."
  (cl-find address my/lifeos-workspaces
           :key (lambda (s) (plist-get s :address))
           :test #'equal))

(defun my/lifeos-workspace--label-for-address (address)
  "Return the leaf display label for ADDRESS."
  (or (and (boundp 'space-tree-space-name-tbl)
           (hash-table-p space-tree-space-name-tbl)
           (gethash address space-tree-space-name-tbl))
      (when-let* ((spec (my/lifeos-workspace--spec-by-address address)))
        (plist-get spec :label))
      (cdr (assoc address my/lifeos-workspace-parent-names))
      (number-to-string (car (last address)))))

(defun my/lifeos-workspace--path-for-address (address)
  "Return the slash-separated display path for ADDRESS (e.g. \"plan/week\")."
  (string-join
   (cl-loop for len from 1 to (length address)
            collect (my/lifeos-workspace--label-for-address
                     (seq-take address len)))
   "/"))

(defun my/lifeos-workspace--wconf-buffers (wconf)
  "Extract unique non-internal buffer names from `window-state-get' WCONF."
  (let (names)
    (cl-labels ((walk (node)
                  (when (consp node)
                    (if (and (eq (car node) 'buffer)
                             (stringp (cadr node)))
                        (let ((name (cadr node)))
                          (unless (string-prefix-p " " name)
                            (cl-pushnew name names :test #'equal)))
                      (walk (car node))
                      (walk (cdr node))))))
      (walk wconf))
    (nreverse names)))

(defun my/lifeos-workspace--active-buffers ()
  "Return unique non-side, non-minibuffer buffer names visible on this frame."
  (let (names)
    (dolist (win (window-list nil 'no-minibuf))
      (unless (window-parameter win 'window-slot)
        (let ((name (buffer-name (window-buffer win))))
          (unless (string-prefix-p " " name)
            (cl-pushnew name names :test #'equal)))))
    (nreverse names)))

(defun my/lifeos-workspace--buffers-for-address (address)
  "Return list of buffer names associated with ADDRESS."
  (cond
   ((and (boundp 'space-tree-current-address)
         (equal address space-tree-current-address))
    (my/lifeos-workspace--active-buffers))
   ((and (boundp 'space-tree-address-wconf-tbl)
         (hash-table-p space-tree-address-wconf-tbl))
    (when-let* ((wconf (gethash address space-tree-address-wconf-tbl)))
      (my/lifeos-workspace--wconf-buffers wconf)))
   (t nil)))

(defun my/lifeos-workspace--all-addresses ()
  "Return all live `space-tree' addresses merged with LifeOS workspace addresses."
  (let ((addrs (make-hash-table :test #'equal)))
    (cl-labels ((add-with-ancestors (addr)
                  (cl-loop for len from 1 to (length addr)
                           do (puthash (seq-take addr len) t addrs)))
                (walk-ht (ht prefix)
                  (when (hash-table-p ht)
                    (maphash (lambda (k child)
                               (let ((addr (append prefix (list k))))
                                 (puthash addr t addrs)
                                 (walk-ht child addr)))
                             ht))))
      (when (and (boundp 'space-tree-tree) (hash-table-p space-tree-tree))
        (walk-ht space-tree-tree nil))
      (dolist (spec my/lifeos-workspaces)
        (add-with-ancestors (plist-get spec :address)))
      (dolist (entry my/lifeos-workspace-parent-names)
        (add-with-ancestors (car entry))))
    (hash-table-keys addrs)))

(defun my/lifeos-workspace--children-of (parent-address all-addresses)
  "Return direct child addresses of PARENT-ADDRESS sorted by space number."
  (let ((target-len (1+ (length parent-address)))
        children)
    (dolist (addr all-addresses)
      (when (and (= (length addr) target-len)
                 (equal (butlast addr) parent-address))
        (push addr children)))
    (sort children (lambda (a b) (< (car (last a)) (car (last b)))))))

(defun my/lifeos-workspace--next-child-number (parent-address)
  "Return the next unused positive child integer under PARENT-ADDRESS.
Avoids colliding with both live `space-tree' nodes and reserved LifeOS
workspace addresses."
  (let* ((all (my/lifeos-workspace--all-addresses))
         (children (my/lifeos-workspace--children-of parent-address all))
         (used (mapcar (lambda (addr) (car (last addr))) children))
         (n 1))
    (while (member n used)
      (setq n (1+ n)))
    n))

(defun my/lifeos-workspace--flatten-tree ()
  "Return pre-order list of node plists covering the entire merged space tree."
  (let ((all (my/lifeos-workspace--all-addresses))
        result)
    (cl-labels
        ((visit (addr prefix-parts is-last depth)
           (let* ((children (my/lifeos-workspace--children-of addr all))
                  (spec (my/lifeos-workspace--spec-by-address addr))
                  (label (my/lifeos-workspace--label-for-address addr))
                  (path (my/lifeos-workspace--path-for-address addr))
                  (open-p (and (boundp 'space-tree-address-wconf-tbl)
                               (hash-table-p space-tree-address-wconf-tbl)
                               (gethash addr space-tree-address-wconf-tbl)
                               t))
                  (active-p (and (boundp 'space-tree-current-address)
                                 (equal addr space-tree-current-address)))
                  (state (cond (active-p 'active)
                               (open-p 'open)
                               (t 'new)))
                  (buffers (my/lifeos-workspace--buffers-for-address addr))
                  (connector (cond
                              ((= depth 0) "")
                              (is-last "└── ")
                              (t "├── ")))
                  (indent (concat (apply #'concat prefix-parts) connector))
                  (child-prefix (if (= depth 0)
                                    prefix-parts
                                  (append prefix-parts
                                          (list (if is-last "    " "│   "))))))
             (push (list :address addr
                         :depth depth
                         :indent indent
                         :label label
                         :path path
                         :lifeos-id (and spec (plist-get spec :id))
                         :description (and spec (plist-get spec :description))
                         :will-open (and spec (plist-get spec :will-open))
                         :children children
                         :state state
                         :buffers buffers)
                   result)
             (let ((count (length children)))
               (cl-loop for child in children
                        for idx from 0
                        do (visit child child-prefix (= idx (1- count))
                                  (1+ depth)))))))
      (let* ((roots (my/lifeos-workspace--children-of nil all))
             (count (length roots)))
        (cl-loop for root in roots
                 for idx from 0
                 do (visit root nil (= idx (1- count)) 0))))
    (nreverse result)))

(defun my/lifeos-workspace--format-tree-row (node)
  "Format merged tree NODE into a searchable, aligned completion candidate."
  (let* ((state (plist-get node :state))
         (active-p (eq state 'active))
         (marker (if active-p (propertize "● " 'face 'success) "  "))
         (indent (propertize (plist-get node :indent) 'face 'shadow))
         (label (propertize (plist-get node :label)
                            'face (cond (active-p 'bold)
                                        ((eq state 'open) 'default)
                                        (t 'shadow))))
         (tree-col (concat marker indent label))
         (tree-width 28)
         (tree-padded
          (concat (truncate-string-to-width tree-col tree-width nil nil "…")
                  (make-string (max 1 (- tree-width (string-width tree-col))) ?\s)))
         (badge (pcase state
                  ('active (propertize "[active]" 'face 'success))
                  ('open   (propertize "[open]  " 'face 'font-lock-keyword-face))
                  (_       (propertize "[new]   " 'face 'shadow))))
         (path (plist-get node :path))
         (depth (plist-get node :depth))
         (buffers (plist-get node :buffers))
         (children (plist-get node :children))
         (detail
          (string-join
           (delq nil
                 (list (when (> depth 0)
                         (propertize path 'face 'shadow))
                       (cond
                        (buffers
                         (propertize
                          (string-join (seq-take buffers 3) ", ")
                          'face 'font-lock-doc-face))
                        ((plist-get node :description)
                         (propertize (plist-get node :description) 'face 'shadow))
                        (children
                         (propertize (format "(%d subspaces)" (length children))
                                     'face 'shadow)))))
           (propertize " · " 'face 'shadow)))
         (line (concat tree-padded " " badge "  " detail)))
    (propertize line 'lifeos-space-node node)))

(defun my/lifeos-workspace--format-preview (cand)
  "Format companion posframe preview text for `space-tree-node' candidate CAND."
  (when-let* ((node (and (stringp cand)
                         (get-text-property 0 'lifeos-space-node cand))))
    (let* ((path (plist-get node :path))
           (addr (plist-get node :address))
           (state (plist-get node :state))
           (desc (plist-get node :description))
           (will-open (plist-get node :will-open))
           (buffers (plist-get node :buffers))
           (children (plist-get node :children))
           (badge (pcase state
                    ('active (propertize "[active]" 'face 'success))
                    ('open   (propertize "[open]" 'face 'font-lock-keyword-face))
                    (_       (propertize "[new]" 'face 'shadow))))
           (header (concat (propertize path 'face 'bold)
                           "  " badge
                           "  " (propertize (format "space %S" addr) 'face 'shadow)))
           (lines (list header
                        (propertize (make-string 60 ?─) 'face 'shadow))))
      (when desc
        (push desc lines))
      (cond
       (buffers
        (push (concat (propertize "Buffers: " 'face 'font-lock-keyword-face)
                      (string-join buffers ", "))
              lines))
       (will-open
        (push (concat (propertize "Opens: " 'face 'font-lock-keyword-face)
                      will-open)
              lines)))
      (when children
        (push (concat (propertize "Subspaces: " 'face 'font-lock-keyword-face)
                      (mapconcat #'my/lifeos-workspace--label-for-address
                                 children ", "))
              lines))
      (push (propertize
             "RET switch / type path to create · M-RET new child here · C-. manage"
             'face 'shadow)
            lines)
      (string-join (nreverse lines) "\n"))))

;;; --- Space-tree mutations & lifecycle ---

(defun my/lifeos-workspace--ensure-ancestors (address)
  "Ensure every proper prefix of ADDRESS exists in `space-tree-tree'."
  (let ((depth (length address)))
    (cl-loop for len from 1 below depth
             for prefix = (seq-take address len)
             do (unless (space-tree--get prefix)
                  (space-tree--set prefix)
                  (puthash prefix (window-state-get)
                           space-tree-address-wconf-tbl))
             do (when-let* ((parent-name
                             (cdr (assoc prefix my/lifeos-workspace-parent-names))))
                  (unless (gethash prefix space-tree-space-name-tbl)
                    (puthash prefix parent-name space-tree-space-name-tbl))))))

(defun my/lifeos-workspace--switch-to-address (address &optional rebuild)
  "Switch to ADDRESS, creating/initializing LifeOS layout when applicable."
  (my/lifeos-workspace--ensure-space-tree)
  (let* ((spec (my/lifeos-workspace--spec-by-address address))
         (setup (and spec (plist-get spec :setup)))
         (existed (space-tree--space-exists-p address)))
    (my/lifeos-workspace--ensure-ancestors address)
    (space-tree-switch-or-create address)
    (unless (gethash address space-tree-space-name-tbl)
      (puthash address (my/lifeos-workspace--label-for-address address)
               space-tree-space-name-tbl))
    (when (and setup (or (not existed) rebuild))
      (funcall setup)
      (space-tree--save-wconf))
    (force-mode-line-update t)
    (message "Workspace: %s (%s)"
             (my/lifeos-workspace--path-for-address address)
             (if (and existed (not rebuild)) "restored" "ready"))
    address))

(defun my/lifeos-workspace-open (id-or-name &optional rebuild)
  "Switch to LifeOS `space-tree' workspace ID-OR-NAME.
Creates and populates its role-based layout lazily on first entry.
When REBUILD (prefix arg) is non-nil, re-runs its layout builder to restore
the default window configuration."
  (my/lifeos-workspace--ensure-space-tree)
  (let ((spec (or (my/lifeos-workspace-spec id-or-name)
                  (user-error "Unknown LifeOS workspace: %S" id-or-name))))
    (my/lifeos-workspace--switch-to-address (plist-get spec :address) rebuild)))

(defun my/lifeos-workspace--find-child-by-label (parent-address segment)
  "Find an existing child address of PARENT-ADDRESS named SEGMENT."
  (let* ((target (downcase (string-trim segment)))
         (all (my/lifeos-workspace--all-addresses))
         (children (my/lifeos-workspace--children-of parent-address all)))
    (cl-find-if
     (lambda (addr)
       (equal (downcase (my/lifeos-workspace--label-for-address addr)) target))
     children)))

(defun my/lifeos-workspace-create-by-path (path)
  "Resolve or create a space at slash-separated PATH and switch to it.
For example, \"writing\" creates a top-level space named \"writing\";
\"work/emacs-ux/tests\" reuses existing \"work\" and creates missing children
along the path."
  (interactive "sNew workspace path (e.g. writing or work/subtask): ")
  (my/lifeos-workspace--ensure-space-tree)
  (let ((segments (seq-filter (lambda (s) (not (string-empty-p s)))
                              (mapcar #'string-trim (split-string path "/")))))
    (unless segments
      (user-error "Workspace path cannot be empty"))
    (let ((parent nil)
          (created nil))
      (dolist (seg segments)
        (if-let* ((existing (my/lifeos-workspace--find-child-by-label parent seg)))
            (progn
              ;; Materialize lazy intermediate ancestors cleanly.
              (unless (space-tree--get existing)
                (my/lifeos-workspace--ensure-ancestors existing)
                (space-tree--set existing)
                (puthash existing (window-state-get)
                         space-tree-address-wconf-tbl))
              (unless (gethash existing space-tree-space-name-tbl)
                (puthash existing (my/lifeos-workspace--label-for-address existing)
                         space-tree-space-name-tbl))
              (setq parent existing))
          (let* ((next (my/lifeos-workspace--next-child-number parent))
                 (addr (append parent (list next))))
            (my/lifeos-workspace--ensure-ancestors addr)
            (space-tree--set addr)
            (puthash addr seg space-tree-space-name-tbl)
            (setq parent addr
                  created t))))
      (if created
          (progn
            ;; Switch to the newly allocated leaf with a fresh clean layout.
            (space-tree--save-wconf)
            (let ((leaf-name (gethash parent space-tree-space-name-tbl)))
              (remhash parent space-tree-address-wconf-tbl)
              (space-tree-switch-or-create parent)
              (puthash parent leaf-name space-tree-space-name-tbl)
              (force-mode-line-update t)
              (message "Created workspace: %s"
                       (my/lifeos-workspace--path-for-address parent))))
        (my/lifeos-workspace--switch-to-address parent))
      parent)))

(defun my/lifeos-workspace--resolve-target-address (target)
  "Extract a `space-tree' address from TARGET, Embark context, or current space."
  (let ((effective (or target my/lifeos-workspace--embark-target)))
    (cond
     ((and (stringp effective) (get-text-property 0 'lifeos-space-node effective))
      (plist-get (get-text-property 0 'lifeos-space-node effective) :address))
     ((and (listp effective) (plist-get effective :address))
      (plist-get effective :address))
     ((and (listp effective) (cl-every #'integerp effective))
      effective)
     (t space-tree-current-address))))

(defun my/lifeos-workspace-create-child (target &optional name)
  "Create a new child workspace under TARGET and switch to it."
  (interactive
   (list (my/lifeos-workspace--resolve-target-address nil) nil))
  (my/lifeos-workspace--ensure-space-tree)
  (let* ((parent (my/lifeos-workspace--resolve-target-address target))
         (parent-path (my/lifeos-workspace--path-for-address parent))
         (child-name (or name
                         (read-string
                          (format "New child under %s: " parent-path)))))
    (when (string-empty-p (string-trim child-name))
      (user-error "Child workspace name cannot be empty"))
    (my/lifeos-workspace-create-by-path
     (concat parent-path "/" (string-trim child-name)))))

(defun my/lifeos-workspace-create-sibling (target &optional name)
  "Create a new sibling workspace next to TARGET and switch to it."
  (interactive
   (list (my/lifeos-workspace--resolve-target-address nil) nil))
  (my/lifeos-workspace--ensure-space-tree)
  (let* ((addr (my/lifeos-workspace--resolve-target-address target))
         (parent (butlast addr))
         (parent-path (and parent (my/lifeos-workspace--path-for-address parent)))
         (sib-name (or name
                       (read-string
                        (if parent-path
                            (format "New sibling under %s: " parent-path)
                          "New top-level workspace: ")))))
    (when (string-empty-p (string-trim sib-name))
      (user-error "Workspace name cannot be empty"))
    (my/lifeos-workspace-create-by-path
     (if parent-path
         (concat parent-path "/" (string-trim sib-name))
       (string-trim sib-name)))))

(defun my/lifeos-workspace-create-top-level (&optional name)
  "Create a new top-level workspace named NAME and switch to it."
  (interactive)
  (my/lifeos-workspace--ensure-space-tree)
  (let ((space-name (or name (read-string "New top-level workspace: "))))
    (when (string-empty-p (string-trim space-name))
      (user-error "Workspace name cannot be empty"))
    (my/lifeos-workspace-create-by-path (string-trim space-name))))

(defun my/lifeos-workspace-rename-node (target &optional new-name)
  "Rename the workspace at TARGET to NEW-NAME."
  (interactive
   (list (my/lifeos-workspace--resolve-target-address nil) nil))
  (my/lifeos-workspace--ensure-space-tree)
  (let* ((addr (my/lifeos-workspace--resolve-target-address target))
         (old (my/lifeos-workspace--label-for-address addr))
         (name (or new-name (read-string (format "Rename '%s' to: " old) old))))
    (when (string-empty-p (string-trim name))
      (user-error "Workspace name cannot be empty"))
    (puthash addr (string-trim name) space-tree-space-name-tbl)
    (force-mode-line-update t)
    (message "Renamed workspace to %s" (my/lifeos-workspace--path-for-address addr))))

(defun my/lifeos-workspace--subtree-addresses (root)
  "Return all live addresses at or beneath ROOT, deepest first."
  (let (found)
    (maphash (lambda (addr _wconf)
               (when (space-tree--prefix-p root addr)
                 (push addr found)))
             space-tree-address-wconf-tbl)
    (sort found (lambda (a b) (> (length a) (length b))))))

(defun my/lifeos-workspace-delete-node (target &optional force)
  "Delete the workspace (and any subspaces) at TARGET.
Prompts for confirmation when subspaces exist unless FORCE is non-nil."
  (interactive
   (list (my/lifeos-workspace--resolve-target-address nil) nil))
  (my/lifeos-workspace--ensure-space-tree)
  (let* ((addr (my/lifeos-workspace--resolve-target-address target))
         (path (my/lifeos-workspace--path-for-address addr))
         (subtree (my/lifeos-workspace--subtree-addresses addr))
         (all-live (hash-table-keys space-tree-address-wconf-tbl))
         (remaining (cl-set-difference all-live subtree :test #'equal)))
    (unless (space-tree--space-exists-p addr)
      (user-error "Workspace '%s' is not open" path))
    (unless remaining
      (user-error "Cannot delete the only open workspace"))
    (when (and (not force) (> (length subtree) 1)
               (not (yes-or-no-p
                     (format "Delete '%s' and its %d subspace(s)? "
                             path (1- (length subtree))))))
      (user-error "Cancelled"))
    ;; If deleting the current space (or its ancestor), move to a surviving space first.
    (when (space-tree--prefix-p addr space-tree-current-address)
      (let ((fallback (or (cl-find-if (lambda (a) (member a remaining))
                                      space-tree-recent-space-list)
                          (car remaining))))
        (space-tree-switch-or-create fallback)))
    (dolist (node subtree)
      (when (space-tree--get (butlast node))
        (space-tree--remove node)))
    (force-mode-line-update t)
    (message "Deleted workspace: %s" path)))

(defun my/lifeos-workspace-reset-node (target)
  "Reset a LifeOS workspace at TARGET to its default window layout."
  (interactive
   (list (my/lifeos-workspace--resolve-target-address nil)))
  (let ((addr (my/lifeos-workspace--resolve-target-address target)))
    (my/lifeos-workspace--switch-to-address addr t)))

;;; --- Visual Tree Switcher (`C-c v') & Embark integration ---

(defun my/lifeos-workspace--candidates ()
  "Return ordered list of propertized visual tree candidate strings."
  (mapcar #'my/lifeos-workspace--format-tree-row
          (my/lifeos-workspace--flatten-tree)))

;;;###autoload
(defun my/lifeos-workspace-switch (&optional rebuild)
  "Open the visual `space-tree' hierarchy navigator inside `vertico-posframe'.

Shows all LifeOS mental-state workspaces and custom spaces in tree order with
live buffer summaries.
- Press RET on a space to switch to it (or type a new name / slash path like
  `work/subtask' + RET to create it anywhere in the hierarchy).
- Press M-RET on any highlighted space to create a child beneath it.
- Press C-. (Embark) on any space to create child/sibling, rename, delete, or
  reset its layout.
- With prefix argument REBUILD (`C-u'), reset the chosen LifeOS workspace."
  (interactive "P")
  (my/lifeos-workspace--ensure-space-tree)
  (let* ((candidates (my/lifeos-workspace--candidates))
         (table (lambda (str pred action)
                  (if (eq action 'metadata)
                      '(metadata (category . space-tree-node)
                                 (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action candidates str pred))))
         (result
          (catch 'lifeos-space-action
            (minibuffer-with-setup-hook
                (lambda ()
                  (let ((map (make-sparse-keymap)))
                    (define-key map (kbd "M-RET")
                                (lambda ()
                                  (interactive)
                                  (let ((cand (when (fboundp 'vertico--candidate)
                                                (vertico--candidate))))
                                    (throw 'lifeos-space-action
                                           (cons 'create-child cand)))))
                    (use-local-map
                     (make-composed-keymap map (current-local-map)))))
              (cons 'select
                    (completing-read
                     (if rebuild
                         "Reset & switch workspace: "
                       "Workspace (RET switch/path · M-RET child · C-. manage): ")
                     table nil nil))))))
    (pcase result
      (`(create-child . ,cand)
       (my/lifeos-workspace-create-child
        (my/lifeos-workspace--resolve-target-address cand)))
      (`(select . ,choice)
       (cond
        ((or (null choice) (string-empty-p (string-trim choice))) nil)
        ((when-let* ((matched (car (member choice candidates)))
                     (node (get-text-property 0 'lifeos-space-node matched)))
           (my/lifeos-workspace--switch-to-address
            (plist-get node :address) rebuild)
           t))
        (t
         (my/lifeos-workspace-create-by-path choice)))))))

(defun my/lifeos-workspace-switch-node (&optional target)
  "Switch to the workspace at TARGET."
  (interactive)
  (my/lifeos-workspace--switch-to-address
   (my/lifeos-workspace--resolve-target-address target)))

(cl-defun my/lifeos-workspace--with-embark-target
    (&rest rest &key run target &allow-other-keys)
  "Bind `my/lifeos-workspace--embark-target' to rich TARGET while RUN executes."
  (let ((my/lifeos-workspace--embark-target target))
    (apply run rest)))

(with-eval-after-load 'embark
  (defvar-keymap my/lifeos-space-embark-map
    :doc "Embark actions for `space-tree' workspaces in `C-c v'."
    :parent embark-general-map
    "RET" #'my/lifeos-workspace-switch-node
    "c" #'my/lifeos-workspace-create-child
    "s" #'my/lifeos-workspace-create-sibling
    "t" #'my/lifeos-workspace-create-top-level
    "r" #'my/lifeos-workspace-rename-node
    "d" #'my/lifeos-workspace-delete-node
    "R" #'my/lifeos-workspace-reset-node)
  (add-to-list 'embark-keymap-alist '(space-tree-node my/lifeos-space-embark-map))
  (dolist (cmd '(my/lifeos-workspace-switch-node
                 my/lifeos-workspace-create-child
                 my/lifeos-workspace-create-sibling
                 my/lifeos-workspace-create-top-level
                 my/lifeos-workspace-rename-node
                 my/lifeos-workspace-delete-node
                 my/lifeos-workspace-reset-node))
    (cl-pushnew #'my/lifeos-workspace--with-embark-target
                (alist-get cmd embark-around-action-hooks))
    (cl-pushnew #'embark--ignore-target
                (alist-get cmd embark-target-injection-hooks))))

;;; --- Top tab-bar breadcrumb (Style A) ---

(defcustom my/lifeos-workspace-tab-bar-enable t
  "When non-nil, display the active `space-tree' breadcrumb in the top tab-bar."
  :type 'boolean
  :group 'my/lifeos)

(defun my/lifeos-workspace--tab-bar-breadcrumb ()
  "Return `tab-bar-format' items for the current `space-tree' breadcrumb."
  (let* ((addr (and (boundp 'space-tree-current-address)
                    space-tree-current-address))
         (depth (length addr))
         (items
          (list
           `(lifeos-space-icon menu-item
             ,(propertize " ✦ " 'face 'font-lock-keyword-face)
             my/lifeos-workspace-switch
             :help "Switch or create workspace (C-c v)"))))
    (if (= depth 0)
        (append items
                `((lifeos-space-empty menu-item
                   ,(propertize "work" 'face 'bold)
                   my/lifeos-workspace-switch
                   :help "Switch or create workspace (C-c v)")))
      (dotimes (i depth)
        (let* ((prefix (seq-take addr (1+ i)))
               (leaf-p (= i (1- depth)))
               (label (my/lifeos-workspace--label-for-address prefix))
               (key (intern (format "lifeos-space-seg-%d" i))))
          (when (> i 0)
            (setq items
                  (append items
                          `((,(intern (format "lifeos-space-sep-%d" i))
                             menu-item
                             ,(propertize " › " 'face 'shadow)
                             ignore)))))
          (setq items
                (append
                 items
                 `((,key menu-item
                    ,(propertize label 'face (if leaf-p 'bold 'shadow))
                    ,(if leaf-p
                         #'my/lifeos-workspace-switch
                       (let ((target prefix))
                         (lambda ()
                           (interactive)
                           (my/lifeos-workspace--switch-to-address target))))
                    :help ,(if leaf-p
                               "Switch or create workspace (C-c v)"
                             (format "Switch to %s"
                                     (my/lifeos-workspace--path-for-address prefix)))))))))
      items)))

(defun my/lifeos-workspace--tab-bar-hint ()
  "Return right-aligned subtle keybinding hint for the top tab-bar."
  `((lifeos-space-hint menu-item
     ,(propertize "C-c v switch · C-c z/x " 'face 'shadow)
     my/lifeos-workspace-switch
     :help "Open workspace tree navigator (C-c v)")))

(defun my/lifeos-workspace--refresh-tab-bar (&rest _)
  "Refresh the top `tab-bar' breadcrumb after `space-tree' changes."
  (force-mode-line-update t))

(defun my/lifeos-workspace-enable-tab-bar ()
  "Enable the minimal frame-wide `space-tree' breadcrumb in Emacs's top `tab-bar'."
  (interactive)
  (require 'tab-bar)
  (setq tab-bar-show t
        tab-bar-auto-width nil
        tab-bar-separator ""
        tab-bar-new-button-show nil
        tab-bar-close-button-show nil
        tab-bar-format '(my/lifeos-workspace--tab-bar-breadcrumb
                         tab-bar-format-align-right
                         my/lifeos-workspace--tab-bar-hint))
  (unless tab-bar-mode
    (tab-bar-mode 1))
  (with-eval-after-load 'space-tree
    (dolist (fn '(space-tree-switch-or-create
                  space-tree-name-current-space
                  space-tree--remove))
      (advice-add fn :after #'my/lifeos-workspace--refresh-tab-bar)))
  (force-mode-line-update t))

(when (and my/lifeos-workspace-tab-bar-enable (not noninteractive))
  (my/lifeos-workspace-enable-tab-bar))

;;; --- Direct mental-state entry commands ---

;;;###autoload
(defun my/lifeos-workspace-work ()
  "Switch to the `work' space (untouched working buffers)."
  (interactive)
  (my/lifeos-workspace-open 'work))

;;;###autoload
(defun my/lifeos-workspace-recover (&optional rebuild)
  "Switch to the `recover' space (`*LifeOS Recover*').
With REBUILD (`C-u'), reset its layout."
  (interactive "P")
  (my/lifeos-workspace-open 'recover rebuild))

;;;###autoload
(defun my/lifeos-workspace-agenda (&optional rebuild)
  "Switch to the `agenda' space (daily LifeOS command board).
With REBUILD (`C-u'), reset its layout."
  (interactive "P")
  (my/lifeos-workspace-open 'agenda rebuild))

;;;###autoload
(defun my/lifeos-workspace-plan (&optional rebuild)
  "Switch to the `plan' space (`org-timegrid-week' + Portfolio Review).
With REBUILD (`C-u'), reset its layout."
  (interactive "P")
  (my/lifeos-workspace-open 'plan rebuild))

;;;###autoload
(defun my/lifeos-workspace-plan-policy (&optional rebuild)
  "Switch to the `plan/policy' space (`planning.org' + Portfolio Review).
With REBUILD (`C-u'), reset its layout."
  (interactive "P")
  (my/lifeos-workspace-open 'plan-policy rebuild))

;;;###autoload
(defun my/lifeos-workspace-groom (&optional rebuild)
  "Switch to the `groom' space (Needs Grooming + `inbox.org').
With REBUILD (`C-u'), reset its layout."
  (interactive "P")
  (my/lifeos-workspace-open 'groom rebuild))

;;;###autoload
(defun my/lifeos-workspace-reflect (&optional rebuild)
  "Switch to the `reflect' space (today's daily note + `habits.org').
With REBUILD (`C-u'), reset its layout."
  (interactive "P")
  (my/lifeos-workspace-open 'reflect rebuild))

(provide 'lifeos-workspaces)

;;; lifeos-workspaces.el ends here
