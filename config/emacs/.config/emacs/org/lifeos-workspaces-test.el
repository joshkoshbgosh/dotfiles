;;; lifeos-workspaces-test.el --- Tests for LifeOS workspaces and overlays -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defconst my/lifeos-workspaces-test-dir
  (file-name-directory (or load-file-name buffer-file-name)))

(let ((emacs-dir (expand-file-name ".." my/lifeos-workspaces-test-dir)))
  (add-to-list 'load-path
               (expand-file-name "straight/repos/space-tree" emacs-dir))
  (load (expand-file-name "org/lifeos-workspaces.el" emacs-dir) nil t))

(ert-deftest my/lifeos-workspaces-define-all-mental-states-with-unique-addresses ()
  (let ((ids (mapcar (lambda (s) (plist-get s :id)) my/lifeos-workspaces))
        (addrs (mapcar (lambda (s) (plist-get s :address)) my/lifeos-workspaces)))
    (dolist (expected '(work recover agenda plan plan-policy groom reflect))
      (should (memq expected ids)))
    (should (= (length addrs) (length (cl-remove-duplicates addrs :test #'equal))))))

(ert-deftest my/lifeos-workspaces-lazy-nested-creation-and-restore ()
  (require 'space-tree)
  (let ((setup-calls 0))
    (space-tree-init)
    (cl-letf (((symbol-function 'my/lifeos-workspace--setup-plan)
               (lambda () (setq setup-calls (1+ setup-calls)))))
      ;; First entry creates ancestor (4) "plan" and child (4 1) "week", runs setup once.
      (my/lifeos-workspace-open 'plan)
      (should (equal space-tree-current-address '(4 1)))
      (should (equal (gethash '(4) space-tree-space-name-tbl) "plan"))
      (should (equal (gethash '(4 1) space-tree-space-name-tbl) "week"))
      (should (= setup-calls 1))
      ;; Switching away and returning restores without re-running setup.
      (my/lifeos-workspace-open 'work)
      (should (equal space-tree-current-address '(1)))
      (my/lifeos-workspace-open 'plan)
      (should (equal space-tree-current-address '(4 1)))
      (should (= setup-calls 1))
      ;; Explicit rebuild re-runs setup.
      (my/lifeos-workspace-open 'plan t)
      (should (= setup-calls 2)))))

(ert-deftest my/lifeos-workspaces-tree-rendering-hierarchy-and-preview ()
  (require 'space-tree)
  (space-tree-init)
  (puthash '(1) "work" space-tree-space-name-tbl)
  (my/lifeos-workspace-create-by-path "work/embark")
  (let* ((candidates (my/lifeos-workspace--candidates))
         (joined (string-join candidates "\n"))
         (week-cand (cl-find-if (lambda (c) (string-match-p "plan/week" c))
                                candidates))
         (embark-cand (cl-find-if (lambda (c) (string-match-p "work/embark" c))
                                  candidates)))
    ;; Tree connectors and nested paths appear in pre-order.
    (should (string-match-p "work" joined))
    (should (string-match-p "└── embark" joined))
    (should (string-match-p "├── week" joined))
    (should (string-match-p "└── policy" joined))
    ;; Candidate strings carry structured node properties and rich previews.
    (should week-cand)
    (should embark-cand)
    (should (equal (plist-get (get-text-property 0 'lifeos-space-node week-cand)
                              :address)
                   '(4 1)))
    (let ((preview (my/lifeos-workspace--format-preview week-cand)))
      (should (string-match-p "plan/week" preview))
      (should (string-match-p "org-timegrid-week" preview)))))

(ert-deftest my/lifeos-workspaces-slash-path-avoids-lifeos-collisions ()
  (require 'space-tree)
  (space-tree-init)
  (puthash '(1) "work" space-tree-space-name-tbl)
  ;; Creating a top-level custom space skips reserved (1..7) -> gets (8).
  (let ((writing-addr (my/lifeos-workspace-create-by-path "writing")))
    (should (equal writing-addr '(8)))
    (should (equal (my/lifeos-workspace--path-for-address writing-addr) "writing")))
  ;; Creating nested path under existing "work" reuses (1) and creates (1 1) -> (1 1 1).
  (let ((deep-addr (my/lifeos-workspace-create-by-path "work/feature/tests")))
    (should (equal deep-addr '(1 1 1)))
    (should (equal (my/lifeos-workspace--path-for-address deep-addr)
                   "work/feature/tests")))
  ;; Creating child under "plan" skips reserved (4 1) & (4 2) -> gets (4 3).
  (let ((q4-addr (my/lifeos-workspace-create-by-path "plan/q4")))
    (should (equal q4-addr '(4 3)))
    (should (equal (my/lifeos-workspace--path-for-address q4-addr) "plan/q4"))))

(ert-deftest my/lifeos-workspaces-child-sibling-rename-and-subtree-delete ()
  (require 'space-tree)
  (space-tree-init)
  (puthash '(1) "work" space-tree-space-name-tbl)
  (let* ((child (my/lifeos-workspace-create-child '(1) "alpha"))
         (sib (my/lifeos-workspace-create-sibling child "beta")))
    (should (equal child '(1 1)))
    (should (equal sib '(1 2)))
    (should (equal (my/lifeos-workspace--path-for-address sib) "work/beta"))
    (my/lifeos-workspace-rename-node sib "gamma")
    (should (equal (my/lifeos-workspace--path-for-address sib) "work/gamma"))
    ;; Delete current space safely moves away and removes it.
    (my/lifeos-workspace-delete-node sib t)
    (should-not (space-tree--space-exists-p sib))
    (should-not (equal space-tree-current-address sib))))

(ert-deftest my/lifeos-workspaces-extracts-buffers-from-wconf ()
  (let ((wconf '(leaf (buffer "*LifeOS Recover*" (selected . t))
                      (buffer " *internal*" (selected . nil))
                      (hc (leaf (buffer "planning.org"))
                          (leaf (buffer "inbox.org"))))))
    (should (equal (my/lifeos-workspace--wconf-buffers wconf)
                   '("*LifeOS Recover*" "planning.org" "inbox.org")))))

(ert-deftest my/vertico-doc-preview-formats-command-and-embark-targets ()
  (let ((vp-file (expand-file-name
                  "../completion/vertico-posframe.el"
                  my/lifeos-workspaces-test-dir)))
    ;; Load only the pure helper definitions without requiring straight/use-package.
    (with-temp-buffer
      (insert-file-contents vp-file)
      (goto-char (point-min))
      (while (re-search-forward "^(defun my/vertico-doc-preview--\\(strip-advice-doc\\|candidate-symbol\\|format\\|text-for-candidate\\)" nil t)
        (goto-char (match-beginning 0))
        (eval (read (current-buffer)) t)))
    (let* ((cmd-res (my/vertico-doc-preview--candidate-symbol "find-file" 'command))
           (embark-cand (propertize "f find-file" 'embark-command 'find-file))
           (embark-res (my/vertico-doc-preview--candidate-symbol embark-cand 'embark-keybinding))
           (doc (my/vertico-doc-preview--format 'find-file 'command)))
      (should (equal cmd-res '(find-file . command)))
      (should (equal embark-res '(find-file . command)))
      (should (stringp doc))
      (should (string-match-p "find-file" doc))
      ;; Multi-line docstring preserved (not truncated to 1 line).
      (should (> (length (split-string doc "\n")) 3)))
    ;; Workspace node preview dispatches via `space-tree-node' category.
    (require 'space-tree)
    (space-tree-init)
    (let* ((cand (car (my/lifeos-workspace--candidates)))
           (preview (my/vertico-doc-preview--text-for-candidate
                     cand 'space-tree-node)))
      (should (stringp preview))
      (should (string-match-p "RET switch" preview)))))

(ert-deftest my/lifeos-workspaces-tab-bar-breadcrumb-renders-path-and-hint ()
  (require 'space-tree)
  (space-tree-init)
  (puthash '(1) "work" space-tree-space-name-tbl)
  (my/lifeos-workspace-create-by-path "work/embark/tests")
  (let* ((items (my/lifeos-workspace--tab-bar-breadcrumb))
         (labels (mapconcat (lambda (item) (nth 2 item)) items ""))
         (hint (nth 2 (car (my/lifeos-workspace--tab-bar-hint)))))
    (should (string-match-p "✦ work › embark › tests" labels))
    (should (string-match-p "C-c v switch" hint))))

(ert-deftest my/which-key-posframe-hide-never-quits-posframe-window ()
  (require 'which-key)
  (let ((wk-file (expand-file-name
                  "../core/which-key.el"
                  my/lifeos-workspaces-test-dir)))
    (with-temp-buffer
      (insert-file-contents wk-file)
      (goto-char (point-min))
      (while (re-search-forward "^(defun my/which-key--posframe-hide " nil t)
        (goto-char (match-beginning 0))
        (eval (read (current-buffer)) t))))
  (let ((which-key--buffer (get-buffer-create " *which-key-test*"))
        (posframe-hidden nil)
        (posframe-deleted nil)
        (side-window-hidden nil))
    (unwind-protect
        (progn
          ;; Active posframe: hides posframe ONLY, never calls side-window hide
          ;; (which calls `quit-windows-on' -> `iconify-frame' on macOS).
          (cl-letf (((symbol-function 'my/which-key--posframe-active-p) (lambda () t))
                    ((symbol-function 'posframe-hide) (lambda (_buf) (setq posframe-hidden t)))
                    ((symbol-function 'which-key--hide-buffer-side-window)
                     (lambda () (setq side-window-hidden t))))
            (my/which-key--posframe-hide)
            (should posframe-hidden)
            (should-not side-window-hidden))
          ;; Inactive posframe: deletes stale posframe before hiding side window.
          (setq posframe-hidden nil posframe-deleted nil side-window-hidden nil)
          (cl-letf (((symbol-function 'my/which-key--posframe-active-p) (lambda () nil))
                    ((symbol-function 'posframe-delete-frame)
                     (lambda (_buf) (setq posframe-deleted t)))
                    ((symbol-function 'which-key--hide-buffer-side-window)
                     (lambda () (setq side-window-hidden t))))
            (my/which-key--posframe-hide)
            (should posframe-deleted)
            (should side-window-hidden)))
      (kill-buffer which-key--buffer))))

(ert-deftest my/overlay-config-files-have-balanced-parens ()
  (dolist (rel '("../completion/vertico-posframe.el"
                 "../core/which-key.el"
                 "lifeos-workspaces.el"))
    (let ((file (expand-file-name rel my/lifeos-workspaces-test-dir)))
      (with-temp-buffer
        (insert-file-contents file)
        (emacs-lisp-mode)
        (should (null (check-parens)))))))

(provide 'lifeos-workspaces-test)
