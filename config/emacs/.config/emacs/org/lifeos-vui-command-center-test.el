;;; lifeos-vui-command-center-test.el --- Headless ERT tests for HUD, Canvas, Spec Kit, Delegate & VUI Table -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(let ((dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path dir t)
  (load (expand-file-name "lifeos-vui-store.el" dir) nil t)
  (load (expand-file-name "lifeos-vui-canvas.el" dir) nil t)
  (load (expand-file-name "lifeos-vui-hud.el" dir) nil t)
  (load (expand-file-name "lifeos-speckit.el" dir) nil t)
  (load (expand-file-name "lifeos-delegate.el" dir) nil t)
  (load (expand-file-name "lifeos-table.el" dir) nil t)
  (load (expand-file-name "lifeos-views.el" dir) nil t))

;;; 1. Emacs 32 Canvas & Visual HUD Tests

(ert-deftest lifeos-vui-canvas-pixel-buffer-and-fallbacks ()
  (should (= #xFF61AFEF (my/lifeos-canvas-hex-to-argb "#61AFEF")))
  (let* ((surf (my/lifeos-canvas-acquire 'test-bar 20 8 "#000000"))
         (vec (plist-get surf :buffer))
         (img (plist-get surf :image)))
    (should (= 160 (length vec)))
    (should (eq 'canvas (plist-get (cdr img) :type)))
    (my/lifeos-canvas-fill-rect surf 2 2 4 4 "#FF0000")
    (should (= #xFFFF0000 (aref vec (+ (* 2 20) 2))))
    (should (= #xFF000000 (aref vec 0))))
  ;; Batch fallback produces crisp Unicode bar and runway
  (let ((my/lifeos-visual-backend 'text))
    (should (equal "█████░░░░░" (my/lifeos-visual-progress-bar 't1 0.5 100 10 "#98C379" "#222222" 10)))
    (let ((strip (my/lifeos-visual-timeline-strip
                  't2 200 14
                  '((:start-ratio 0.2 :end-ratio 0.4 :color "#61AFEF" :char ?▓))
                  0.5 "#222222")))
      (should (string-match-p "▓" strip))
      (should (string-match-p "┃" strip)))))

(ert-deftest lifeos-vui-hud-clarity-runway-and-vega-specs ()
  (let* ((tasks (list
                 (list :id "t1" :todo "TODO" :deadline "2026-12-02" :remaining 60 :needs-grooming-p nil)
                 (list :id "t2" :todo "TODO" :deadline "2026-12-03" :remaining nil :needs-grooming-p t)))
         (projs (list
                 (list :id "p1" :title "Essay 2" :todo "TODO" :deadline "2026-12-05"
                       :left 180 :feasibility "FITS" :needs-grooming-p nil)))
         (clarity (my/lifeos-hud-clarity-metrics tasks projs "2026-11-29"))
         (now (encode-time 0 0 11 29 11 2026))
         (runway (my/lifeos-hud-runway-segments
                  now
                  '((:start-min 780 :end-min 840 :prep-min 30 :label "Class"))
                  '((:start-min 600 :end-min 660 :label "Essay"))))
         (gantt (my/lifeos-hud-gantt-vega-spec projs "2026-11-29"))
         (ints (my/lifeos-hud-intentions-vega-spec
                '((:name "School" :target-hours 25 :actual-hours 10 :planned-hours 8)))))
    (should (= 3 (plist-get clarity :total-items)))
    (should (= 2 (plist-get clarity :groomed-items)))
    (should (= 67 (plist-get clarity :clarity-pct)))
    ;; Runway prep/leave buffer + next hard stop
    (should (= 3 (length (plist-get runway :segments))))
    (should (= 90 (plist-get (plist-get runway :next-hard) :minutes-until-leave)))
    ;; Vega-Lite 6 specs ready for `eas.el'
    (should (equal "bar" (alist-get 'type (alist-get 'mark gantt))))
    (should (= 1 (length (alist-get 'values (alist-get 'data gantt)))))
    (should (= 3 (length (alist-get 'values (alist-get 'data ints)))))))

;;; 2. Global GitHub Spec Kit Scanner Tests

(ert-deftest lifeos-speckit-global-discovery-and-tasks-parsing ()
  (let* ((tmp (make-temp-file "lifeos-speckit-test-" t))
         (repo-a (expand-file-name "repo-alpha" tmp))
         (feat-1 (expand-file-name "specs/001-cool-ui" repo-a))
         (feat-2 (expand-file-name "specs/002-draft-idea" repo-a)))
    (unwind-protect
        (progn
          (make-directory (expand-file-name ".specify/memory" repo-a) t)
          (make-directory feat-1 t)
          (make-directory feat-2 t)
          (with-temp-file (expand-file-name ".specify/memory/constitution.md" repo-a)
            (insert "# Constitution\n"))
          (with-temp-file (expand-file-name "spec.md" feat-1) (insert "# Spec\n"))
          (with-temp-file (expand-file-name "tasks.md" feat-1)
            (insert "## Phase 1\n- [x] T001 Setup store\n- [ ] T002 [P] Build table\n"))
          (with-temp-file (expand-file-name "spec.md" feat-2) (insert "# Draft\n"))
          (let* ((rows (my/lifeos-speckit-rows (list tmp)))
                 (r1 (seq-find (lambda (r) (equal (plist-get r :feature) "001-cool-ui")) rows))
                 (r2 (seq-find (lambda (r) (equal (plist-get r :feature) "002-draft-idea")) rows))
                 (prompt (my/lifeos-speckit-build-stage-prompt "implement" r1 nil "/tmp/rev.json")))
            (should (= 2 (length rows)))
            (should (equal "Implement" (plist-get r1 :stage)))
            (should (equal "1/2 (50%)" (my/lifeos-speckit-feature-progress "repo-alpha:001-cool-ui" (list tmp))))
            (should (string-match-p "T002" (plist-get r1 :next_task)))
            (should (equal "Specify" (plist-get r2 :stage)))
            (should (string-match-p "/speckit.implement" prompt))
            (should (string-match-p "constitution.md" prompt))
            (should (string-match-p "/tmp/rev.json" prompt))))
      (delete-directory tmp t))))

;;; 3. Worktree-First Agent Delegation + `diff-review` + `space-tree` Tests

(ert-deftest lifeos-delegate-worktree-diff-review-and-launch ()
  (let* ((tmp (make-temp-file "lifeos-delegate-test-" t))
         (repo (expand-file-name "demo-repo" tmp))
         (org-file (expand-file-name "tasks.org" tmp))
         (my/lifeos-delegate-worktree-root (expand-file-name "wts" tmp))
         (my/lifeos-delegate-coordinator-sync nil)
         (my/lifeos-vui-debounce-seconds 0)
         (supertag--initialized nil)
         (opened-space nil)
         (opened-review nil)
         (started-shell nil))
    (unwind-protect
        (progn
          ;; Create disposable git repo with an initial commit
          (make-directory repo t)
          (let ((default-directory (file-name-as-directory repo)))
            (process-file "git" nil nil nil "init" "-b" "main")
            (process-file "git" nil nil nil "config" "user.email" "test@example.com")
            (process-file "git" nil nil nil "config" "user.name" "Test")
            (with-temp-file (expand-file-name "README.md" repo) (insert "hello\n"))
            (process-file "git" nil nil nil "add" "README.md")
            (process-file "git" nil nil nil "commit" "-m" "init"))
          (with-temp-file org-file
            (insert "* TODO Build chart #task\n:PROPERTIES:\n:ID: del-1\n:END:\n"))
          (let* ((row (list :id "del-1" :kind 'task :title "Build chart"
                            :file org-file :blocked-p t
                            :raw-properties (list :REPO repo)))
                 (draft (my/lifeos-delegate-make-draft row))
                 (pf (my/lifeos-delegate-preflight row)))
            ;; Defaults to worktree = t and detects dependency blocker
            (should (eq t (plist-get draft :use-worktree)))
            (should (plist-get pf :blocked-p))
            (should (seq-some (lambda (w) (string-match-p "depends-on" w))
                              (plist-get pf :warnings)))
            ;; Launch with mocked space-tree / agent-shell / diff-review
            (plist-put draft :ignore-deps t)
            (cl-letf (((symbol-function 'my/lifeos-workspace-open-agent)
                       (lambda (slug fn) (setq opened-space slug) (funcall fn)))
                      ((symbol-function 'my/lifeos-delegate--start-agent-shell)
                       (lambda (harness dir _prompt)
                         (setq started-shell (list harness dir))
                         (get-buffer-create "*mock-agent-shell*")))
                      ((symbol-function 'diff-review-find-file)
                       (lambda (f) (setq opened-review f))))
              (let ((session (my/lifeos-delegate-launch draft)))
                (should (equal "build-chart" opened-space))
                (should (file-directory-p (plist-get session :workdir)))
                (should (file-exists-p opened-review))
                (should (equal "Review ready"
                               (plist-get (my/lifeos-delegate-read-diff-review-summary opened-review) :label)))
                (should (equal "claude-code" (car started-shell)))
                ;; Verify Org heading recorded durable delegation properties
                (with-temp-buffer
                  (insert-file-contents org-file)
                  (let ((txt (buffer-string)))
                    (should (string-match-p ":AGENT_BRANCH:[ \t]+agent/build-chart" txt))
                    (should (string-match-p ":DIFF_REVIEW_FILE:" txt))
                    (should (string-match-p ":AGENT_SPACE:[ \t]+work/agent/build-chart" txt))))))))
      (when-let* ((b (get-file-buffer org-file))) (kill-buffer b))
      (when-let* ((b (get-buffer "*mock-agent-shell*"))) (kill-buffer b))
      (remhash "build-chart" my/lifeos-delegate--sessions)
      (delete-directory tmp t))))

;;; 4. Real `vui-mount` Table, Live Re-render & 2D Embark Key Parity Tests

(ert-deftest lifeos-table-vui-mount-live-update-and-embark-parity ()
  (let* ((my/lifeos-vui-debounce-seconds 0)
         (my/lifeos-visual-backend 'text)
         (vui-render-delay nil)
         (dynamic-rows
          (list (list :id "t1" :kind 'task :title "Write essay" :todo "TODO" :priority "A"
                      :project "Philosophy" :deadline "2026-12-03" :remaining 90
                      :work_mode "Deep" :impact "High" :status_badge "READY" :needs-grooming-p nil)))
         (my/lifeos-vui-custom-providers
          (list (cons 'tasks (lambda () dynamic-rows))
                (cons 'projects (lambda () nil))))
         (buf-name "*test-lifeos-vui-cc*"))
    (unwind-protect
        (progn
          (my/lifeos-command-center 'now 'tasks 'actionable buf-name)
          (with-current-buffer buf-name
            (should (string-match-p "Write essay" (buffer-string)))
            ;; Responsive column hiding on narrow vs wide widths
            (let ((cols (my/lifeos-vui-database-columns 'tasks)))
              (should (< (length (my/lifeos-table-visible-columns cols 75))
                         (length (my/lifeos-table-visible-columns cols 160)))))
            ;; 2D Embark target discovery on a rendered cell
            (goto-char (point-min))
            (should (search-forward "Write essay" nil t))
            (goto-char (match-beginning 0))
            (let ((target (my/lifeos-table--embark-cell-target)))
              (should (eq 'lifeos-cell (car target)))
              (should (string-match-p "Write essay" (cadr target))))
            ;; Embark-first 1:1 key parity with direct table keymap
            (dolist (key '("RET" "e" "t" "d" "E" "m" "i" "x" "=" "!" "s" "g" "D" "o"))
              (should (eq (keymap-lookup my/lifeos-table-embark-cell-map key)
                          (keymap-lookup my/lifeos-table-nav-mode-map key))))
            ;; Live reactive re-render when store emits change
            (setq dynamic-rows
                  (append dynamic-rows
                          (list (list :id "t2" :kind 'task :title "Live Shader Fix" :todo "NEXT"
                                      :priority "A" :project "Game Dev" :deadline "2026-12-01"
                                      :remaining 45 :work_mode "Deep" :impact "High"
                                      :status_badge "READY" :needs-grooming-p nil))))
            (run-hooks 'my/lifeos-vui-store-changed-hook)
            (vui-flush-sync)
            (should (string-match-p "Live Shader Fix" (buffer-string)))))
      (when (get-buffer buf-name)
        (vui-unmount buf-name)
        (kill-buffer buf-name)))))

(provide 'lifeos-vui-command-center-test)
;;; lifeos-vui-command-center-test.el ends here
