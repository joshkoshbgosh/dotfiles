;;; lifeos-agenda-test.el --- Tests for the LifeOS agenda -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(defconst my/lifeos-agenda-test-directory
  (file-name-directory (or load-file-name buffer-file-name)))

(let ((directory my/lifeos-agenda-test-directory))
  (load (expand-file-name "lifeos-planning.el" directory) nil t)
  (load (expand-file-name "lifeos-forecast.el" directory) nil t)
  (load (expand-file-name "lifeos-schedule.el" directory) nil t)
  (load (expand-file-name "lifeos-solver.el" directory) nil t)
  (load (expand-file-name "lifeos-agenda.el" directory) nil t))

(defmacro my/lifeos-agenda-test-with-buffers (&rest body)
  "Run BODY with live source and agenda buffers."
  (declare (indent 0) (debug t))
  `(let ((source (generate-new-buffer " *lifeos-agenda-source*"))
         (agenda (generate-new-buffer " *lifeos-agenda-test*")))
     (unwind-protect
         (progn
           (with-current-buffer source
             (org-mode)
             (setq-local org-todo-keywords
                         '((sequence "TODO" "NEXT" "WAITING" "SOMEDAY"
                                     "|" "DONE" "CANCELLED"))))
           (with-current-buffer agenda (org-agenda-mode))
           ,@body)
       (kill-buffer source)
       (kill-buffer agenda))))

(ert-deftest my/lifeos-agenda-command-is-the-dashboard ()
  (let ((command (assoc "d" org-agenda-custom-commands)))
    (should command)
    (should (equal (nth 1 command) "LifeOS dashboard"))
    (should (eq (nth 2 command) 'agenda))
    (should (string-match-p "my/lifeos-agenda--append-dashboard"
                            (prin1-to-string command)))))

(ert-deftest my/lifeos-agenda-ready-renders-only-unblocked-valid-work ()
  (my/lifeos-agenda-test-with-buffers
    (let (ready-marker blocked-marker)
      (with-current-buffer source
        (insert "* TODO Ready #task\n* TODO Blocked #task\n")
        (goto-char (point-min))
        (setq ready-marker (copy-marker (point)))
        (forward-line 1)
        (setq blocked-marker (copy-marker (point))))
      (let* ((ready (list :id "ready" :title "Ready" :state "TODO"
                          :eligible t :executable t :minutes 20
                          :work-mode "Shallow" :priority "B" :impact "High"
                          :marker ready-marker))
             (blocked (list :id "blocked" :title "Blocked" :state "TODO"
                            :eligible t :executable t :minutes 30
                            :priority "A" :impact "High" :marker blocked-marker))
             (snapshot (list :analysis
                             (list :all-records (list ready blocked)
                                   :edges '(("ready") ("blocked" "dependency"))))))
        (with-current-buffer agenda
          (setq-local my/lifeos-agenda--snapshot snapshot)
          (cl-letf (((symbol-function 'my/lifeos-agenda--refresh-snapshot)
                     (lambda () my/lifeos-agenda--snapshot)))
            (my/lifeos-agenda-ready ""))
          (let ((text (buffer-string)))
            (should (string-match-p "Ready" text))
            (should-not (string-match-p "Blocked" text)))
          (goto-char (point-min))
           (forward-line 1)
           (should (eq (marker-buffer (org-get-at-bol 'org-marker)) source)))))))

(ert-deftest my/lifeos-agenda-routines-shows-every-daily-period ()
  (my/lifeos-agenda-test-with-buffers
    (with-current-buffer agenda
      (cl-letf (((symbol-function 'my/lifeos-agenda--routine-records)
                 (lambda (period)
                   (list (list :state "TODO" :title (capitalize period))))))
        (my/lifeos-agenda-routines ""))
      (let ((text (buffer-string)))
        (should (string-match-p "Morning routine" text))
        (should (string-match-p "Afternoon routine" text))
        (should (string-match-p "Evening routine" text))))))

(ert-deftest my/lifeos-agenda-status-renders-computed-meta-values ()
  (my/lifeos-agenda-test-with-buffers
    (let ((summaries (make-hash-table :test #'equal)))
      (puthash "project" '(:unplaced-count 2) summaries)
      (with-current-buffer agenda
        (setq-local my/lifeos-agenda--snapshot
                    (list :analysis
                          '(:invalid-records (bad)
                            :projects ((:definition-status incomplete)))
                          :forecast '(:data-errors (one two three))
                          :summaries summaries))
        (cl-letf (((symbol-function 'my/lifeos-solver--portfolio-evidence-state)
                   (lambda (&rest _) "CURRENT"))
                  ((symbol-function 'my/lifeos-schedule-portfolio-status)
                   (lambda (&rest _) "AT RISK"))
                  ((symbol-function 'my/lifeos-agenda--calendar-status)
                   (lambda () "STALE")))
          (my/lifeos-agenda-status ""))
        (let ((text (buffer-string)))
          (should (string-match-p "Planning: AT RISK" text))
          (should (string-match-p "Evidence: CURRENT" text))
          (should (string-match-p "Calendar: STALE" text))
          (should (string-match-p "Needs info: 3 headings, 1 projects" text))
          (should (string-match-p "Unplaced: 2" text)))
        (goto-char (point-min))
        (forward-line 1)
        (should (eq (get-text-property (point) 'lifeos-agenda-target)
                    'status))))))

(ert-deftest my/lifeos-agenda-projects-groups-all-projects-by-attention ()
  (my/lifeos-agenda-test-with-buffers
    (let (risk-marker local-marker inactive-marker
          (summaries (make-hash-table :test #'equal)))
      (with-current-buffer source
        (insert "* TODO Risk #project\n* TODO Local #project\n* SOMEDAY Later #project\n")
        (goto-char (point-min))
        (setq risk-marker (copy-marker (point)))
        (forward-line 1)
        (setq local-marker (copy-marker (point)))
        (forward-line 1)
        (setq inactive-marker (copy-marker (point))))
      (puthash "risk" '(:unplaced-count 1 :left-minutes 60) summaries)
      (puthash "local" '(:unplaced-count 0 :left-minutes 30 :tightness 60) summaries)
      (puthash "later" '(:unplaced-count 0 :left-minutes 0) summaries)
      (with-current-buffer agenda
        (setq-local
         my/lifeos-agenda--snapshot
         (list
          :analysis
          (list :projects
                (list
                 (list :key "risk" :title "Risk" :id "risk"
                       :commitment 'committed :definition-status 'detailed
                       :remaining-effort-minutes 60 :marker risk-marker)
                 (list :key "local" :title "Local" :id "local"
                       :commitment 'committed :definition-status 'detailed
                       :remaining-effort-minutes 30 :marker local-marker)
                 (list :key "later" :title "Later" :id "later" :state "SOMEDAY"
                       :commitment 'uncommitted :definition-status 'detailed
                       :marker inactive-marker)))
          :summaries summaries))
        (cl-letf (((symbol-function 'my/lifeos-solver--portfolio-evidence-state)
                   (lambda (&rest _) "LOCAL ONLY")))
          (my/lifeos-agenda-projects ""))
        (let ((text (buffer-string)))
          (should (string-match-p "Projects needing attention" text))
          (should (string-match-p "AT RISK[[:space:]]+Risk" text))
          (should (string-match-p "Projects on track" text))
          (should (string-match-p "LOCAL[[:space:]]+Local" text))
          (should (string-match-p "Inactive / uncommitted projects" text))
          (should (string-match-p "INACTIVE[[:space:]]+Later" text)))
        (goto-char (point-min))
        (search-forward "Risk")
        (beginning-of-line)
        (should (eq (marker-buffer (org-get-at-bol 'org-marker)) source))))))

(ert-deftest my/lifeos-agenda-status-is-an-embark-target ()
  (with-temp-buffer
    (org-agenda-mode)
    (let ((inhibit-read-only t))
      (insert (propertize "Planning status\n"
                          'lifeos-agenda-target 'status)))
    (goto-char (point-min))
    (pcase-let ((`(,type ,_target ,start . ,end)
                 (my/lifeos-agenda--embark-target)))
      (should (eq type 'lifeos-status))
      (should (= start (line-beginning-position)))
      (should (= end (line-end-position))))))

(ert-deftest my/lifeos-agenda-formats-relative-dates-with-targeted-faces ()
  (let ((today (org-time-string-to-absolute "2026-11-28")))
    (let ((overdue (my/lifeos-agenda--format-relative-date "<2026-11-27 Fri>" today))
          (due-today (my/lifeos-agenda--format-relative-date "<2026-11-28 Sat>" today))
          (in-five (my/lifeos-agenda--format-relative-date "<2026-12-03 Thu>" today))
          (none (my/lifeos-agenda--format-relative-date nil today)))
      (should (string-match-p "^1d ago" overdue))
      (should (eq (get-text-property 0 'face overdue) 'my/lifeos-agenda-error))
      (should (string-match-p "2026-11-27" (get-text-property 0 'help-echo overdue)))
      (should (string-match-p "^today" due-today))
      (should (eq (get-text-property 0 'face due-today) 'my/lifeos-agenda-warning))
      (should (string-match-p "^in 5d" in-five))
      (should (eq (get-text-property 0 'face in-five) 'default))
      (should (string-match-p "^—" none))
      (should (eq (get-text-property 0 'face none) 'my/lifeos-agenda-muted)))))

(ert-deftest my/lifeos-agenda-uses-targeted-styling-not-whole-line-washes ()
  (let* ((today (org-time-string-to-absolute "2026-11-28"))
         (task-row (my/lifeos-agenda--format-task-row
                    (list :state "TODO" :title "Fix wiring" :minutes 30
                          :work-mode "Deep" :deadline "<2026-12-03 Thu>")
                    "GROOM" today))
         (proj-row (my/lifeos-agenda--format-project-row
                    (list :project (list :title "Solar panel"
                                         :deadline "<2026-12-03 Thu>"
                                         :definition-status 'incomplete
                                         :commitment 'committed
                                         :diagnostics '((:message "missing estimate")))
                          :summary '(:unplaced-count 0)
                          :status "NEED INFO")
                    today))
         (routine-row (my/lifeos-agenda--format-routine-row
                       (list :state "TODO" :title "Morning stretch"))))
    ;; Badge is colored, title stays un-washed (nil face).
    (should (eq (get-text-property 0 'face task-row) 'my/lifeos-agenda-error))
    (let ((title-pos (string-search "Fix wiring" task-row)))
      (should title-pos)
      (should (null (get-text-property title-pos 'face task-row))))
    (should (eq (get-text-property 0 'face proj-row) 'my/lifeos-agenda-error))
    (let ((proj-pos (string-search "Solar panel" proj-row)))
      (should proj-pos)
      (should (null (get-text-property proj-pos 'face proj-row))))
    ;; Routine TODO keyword has Org's native TODO face; title is un-washed.
    (should (get-text-property 0 'face routine-row))
    (let ((r-pos (string-search "Morning stretch" routine-row)))
      (should r-pos)
      (should (null (get-text-property r-pos 'face routine-row))))))

(ert-deftest my/lifeos-agenda-mouse-face-does-not-span-newlines ()
  (my/lifeos-agenda-test-with-buffers
    (let (m1 m2)
      (with-current-buffer source
        (insert "* TODO First\n* TODO Second\n")
        (goto-char (point-min))
        (setq m1 (copy-marker (point)))
        (forward-line 1)
        (setq m2 (copy-marker (point))))
      (with-current-buffer agenda
        (let ((inhibit-read-only t))
          (my/lifeos-agenda--insert-heading-row "TODO First" m1)
          (my/lifeos-agenda--insert-heading-row "TODO Second" m2))
        (goto-char (point-min))
        (should (eq (get-text-property (point) 'mouse-face) 'highlight))
        (end-of-line)
        ;; Trailing newline must NOT carry mouse-face so adjacent rows stay distinct.
        (should-not (get-text-property (point) 'mouse-face))
        (forward-line 1)
        (should (eq (get-text-property (point) 'mouse-face) 'highlight))))))

(ert-deftest my/lifeos-agenda-places-morning-routine-above-today-items ()
  (my/lifeos-agenda-test-with-buffers
    (with-current-buffer agenda
      (let ((inhibit-read-only t))
        (insert "Today\n  calendar: 10:00 Standup\n"))
      (cl-letf (((symbol-function 'my/lifeos-agenda--routine-records)
                 (lambda (period)
                   (list (list :state "TODO"
                               :title (format "%s item" (capitalize period))))))
                ((symbol-function 'my/lifeos-agenda-ready) #'ignore)
                ((symbol-function 'my/lifeos-agenda-attention) #'ignore)
                ((symbol-function 'my/lifeos-agenda-status) #'ignore)
                ((symbol-function 'my/lifeos-agenda-projects) #'ignore))
        (my/lifeos-agenda--append-dashboard))
      (let* ((text (buffer-string))
             (morning-pos (string-search "Morning routine" text))
             (standup-pos (string-search "10:00 Standup" text))
             (afternoon-pos (string-search "Afternoon routine" text))
             (evening-pos (string-search "Evening routine" text)))
        (should (and morning-pos standup-pos afternoon-pos evening-pos))
        (should (< morning-pos standup-pos))
        (should (< standup-pos afternoon-pos))
        (should (< afternoon-pos evening-pos))))))

(provide 'lifeos-agenda-test)
