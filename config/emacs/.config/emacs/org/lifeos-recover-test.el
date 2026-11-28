;;; lifeos-recover-test.el --- Tests for LifeOS Recover & Replan -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'seq)

(defconst my/lifeos-recover-test-directory
  (file-name-directory (or load-file-name buffer-file-name)))

(let ((directory my/lifeos-recover-test-directory))
  (load (expand-file-name "lifeos-planning.el" directory) nil t)
  (load (expand-file-name "lifeos-forecast.el" directory) nil t)
  (load (expand-file-name "lifeos-schedule.el" directory) nil t)
  (load (expand-file-name "lifeos-solver.el" directory) nil t)
  (load (expand-file-name "lifeos-agenda.el" directory) nil t)
  (load (expand-file-name "lifeos-recover.el" directory) nil t)
  (load (expand-file-name "lifeos-replan.el" directory) nil t))

;;; Test fixture helpers

(defun my/lifeos-recover-test--time (date clock)
  "Return Emacs time for local DATE and CLOCK."
  (my/lifeos--date-time date clock))

(defun my/lifeos-recover-test--minute (date clock)
  "Return epoch minute for local DATE and CLOCK."
  (my/lifeos-recover--time-to-minute (my/lifeos-recover-test--time date clock)))

(defmacro my/lifeos-recover-test-env (date clock &rest body)
  "Execute BODY with clean ephemeral Recover/Replan state at DATE CLOCK."
  (declare (indent 2) (debug t))
  `(let ((my/lifeos-recover--daily-overrides (make-hash-table :test #'equal))
         (my/lifeos-recover--pending-requests (make-hash-table :test #'equal))
         (my/lifeos-recover--current-snapshot nil)
         (my/lifeos-recover--now-function
          (lambda () (my/lifeos-recover-test--time ,date ,clock)))
         (my/lifeos-recover--active-clock-function (lambda () nil))
         (my/lifeos-recover--calendar-events-function (lambda (_d) nil))
         (my/lifeos-recover--inbox-function (lambda () nil))
         (my/lifeos-plan-adapter-override my/lifeos-plan-builtin-adapter)
         (my/lifeos-schedule-draft-provider nil)
         (my/lifeos-replan-solver-function nil)
         (my/lifeos-replan--active-preview nil)
         (my/lifeos-recover-detail-display-action
          '((display-buffer-reuse-window display-buffer-same-window)))
         (my/lifeos-project-analysis-stale nil)
         (my/lifeos-solver-process nil)
         (my/lifeos-solver-last-good-result nil)
         (my/lifeos-solver-last-good-request-context nil))
     (unwind-protect
         (progn ,@body)
       (dolist (bname (list my/lifeos-recover-buffer-name
                            my/lifeos-recover-detail-buffer-name
                            my/lifeos-replan-buffer-name))
         (when-let* ((buf (get-buffer bname)))
           (kill-buffer buf))))))

(defun my/lifeos-recover-test--task (id title &rest plist)
  "Create a normalized eligible executable task plist."
  (append plist
          (list :id id :title title :state "TODO"
                :eligible t :executable t :minutes 30
                :work-mode "Deep" :priority "B" :impact "Medium"
                :deadline nil :project-id nil :diagnostics nil)))

;;; 6.1 Reconciled 6-step precedence, tie-breaking, alternatives, overrides, rollover

(ert-deftest my/lifeos-recover-precedence-tier1-imminent-prep-overrides-clock ()
  (my/lifeos-recover-test-env "2026-11-28" "14:05"
    (let* ((appt-start (my/lifeos-recover-test--minute "2026-11-28" "15:00"))
           (appt-end (my/lifeos-recover-test--minute "2026-11-28" "16:00"))
           (t1 (my/lifeos-recover-test--task "t1" "Active task"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list t1) :edges nil :projects nil)
                  :calendar-events (list (list :id "ev1" :title "Clinic visit"
                                               :start appt-start :end appt-end
                                               :attendance "in-person"
                                               :travel-minutes 30 :margin-minutes 10
                                               :prep-minutes 15
                                               :checklist '("Wallet" "Keys")))
                  :calendar-status "CURRENT"
                  :active-clock (list :id "t1" :title "Active task" :state "TODO"
                                      :elapsed-minutes 12)
                  :intentions :none :inbox-items :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (should (= (my/lifeos-recover-recommendation-tier rec) 1))
        (should (eq (my/lifeos-recover-recommendation-kind rec) 'prep-leave))
        (should (string-match-p "Clinic visit" (my/lifeos-recover-recommendation-title rec)))
        (should (my/lifeos-recover-recommendation-switch-justification rec))))))

(ert-deftest my/lifeos-recover-precedence-tier2-active-clock-beats-accepted-and-ready ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((t1 (my/lifeos-recover-test--task "t1" "Clocked task"))
           (t2 (my/lifeos-recover-test--task "t2" "Accepted task"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list t1 t2) :edges nil :projects nil)
                  :active-clock (list :id "t1" :title "Clocked task" :state "TODO"
                                      :elapsed-minutes 20)
                  :calendar-status "CURRENT"
                  :intentions :none :inbox-items :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (should (= (my/lifeos-recover-recommendation-tier rec) 2))
        (should (eq (my/lifeos-recover-recommendation-kind rec) 'active-clock))
        (should (string-match-p "Clocked task" (my/lifeos-recover-recommendation-title rec)))))))

(ert-deftest my/lifeos-recover-precedence-tier4-repair-then-near-prereq-and-tie-break ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    ;; 4b: actionable prerequisite beats unrelated ready task & bare overdue task
    (let* ((overdue (my/lifeos-recover-test--task
                     "overdue-1" "Room booking" :deadline "<2026-11-20 Fri>"))
           (prereq-b (my/lifeos-recover-test--task "p-b" "Ask Lee for proof"))
           (prereq-a (my/lifeos-recover-test--task "p-a" "Confirm template"))
           (target (my/lifeos-recover-test--task
                    "poster" "Poster submission" :deadline "<2026-12-01 Tue 12:00>"))
           (ready (my/lifeos-recover-test--task "ready-1" "Clean desk" :priority "A"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list overdue prereq-b prereq-a target ready)
                                  :edges '(("poster" "p-b" "p-a"))
                                  :projects nil)
                  :calendar-status "CURRENT"
                  :intentions :none :inbox-items :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (should (= (my/lifeos-recover-recommendation-tier rec) 4))
        (should (eq (my/lifeos-recover-recommendation-kind rec) 'near-prerequisite))
        ;; Tie-breaker on same affected deadline picks stable ID "p-a" over "p-b"
        (should (equal (my/lifeos-recover-source-id-id
                        (my/lifeos-recover-recommendation-source-id rec))
                       "p-a"))
        ;; Bare overdue item routed to DECISIONS -> past-due with "still needed?"
        (let ((past (alist-get 'past-due (my/lifeos-recover-snapshot-decisions snap))))
          (should (= (length past) 1))
          (should (string-match-p "still needed\\?"
                                  (my/lifeos-recover-decision-summary (car past)))))))
    ;; 4a: demonstrated deadline violation with actionable repair beats 4b
    (let* ((repair (my/lifeos-recover-test--task
                    "rep-1" "Cut poster scope"
                    :deadline "<2026-11-29 Sun>"
                    :deadline-violation-repair "Deadline violation: shorten deliverable."))
           (prereq (my/lifeos-recover-test--task "p-1" "Ask Lee"))
           (target (my/lifeos-recover-test--task
                    "poster" "Poster submission" :deadline "<2026-12-01 Tue>"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list repair prereq target)
                                  :edges '(("poster" "p-1")) :projects nil)
                  :calendar-status "CURRENT"
                  :intentions :none :inbox-items :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (should (= (my/lifeos-recover-recommendation-tier rec) 4))
        (should (eq (my/lifeos-recover-recommendation-kind rec) 'deadline-repair))
        (should (equal (my/lifeos-recover-recommendation-title rec) "Cut poster scope"))))))

(ert-deftest my/lifeos-recover-precedence-tier5-solver-vs-local-and-bounded-alternatives ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((tasks (cl-loop for i from 1 to 8
                           collect (my/lifeos-recover-test--task
                                    (format "t-%d" i)
                                    (format "Task %d" i)
                                    :minutes 20
                                    :work-mode (if (= i 6) "Shallow" "Deep"))))
           (s-start (my/lifeos-recover-test--minute "2026-11-28" "13:45"))
           (s-end (my/lifeos-recover-test--minute "2026-11-28" "14:05"))
           (solver-res `((requestId . "req-1")
                         (baseline . ((feasibility . "PROVEN FEASIBLE")
                                      (placements . (((taskId . "t-3")
                                                      (start . ,s-start)
                                                      (end . ,s-end))))))))
           (solver-ctx (list :request '((requestId . "req-1")) :analysis t))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records tasks :edges nil :projects nil)
                  :solver-result solver-res
                  :solver-context solver-ctx
                  :calendar-status "CURRENT"
                  :intentions :none :inbox-items :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap))
            (alts (my/lifeos-recover-snapshot-alternatives snap)))
        (should (= (my/lifeos-recover-recommendation-tier rec) 5))
        (should (eq (my/lifeos-recover-recommendation-kind rec) 'solver-placement))
        (should (eq (my/lifeos-recover-recommendation-provenance rec) 'coordinator-solver))
        (should (equal (my/lifeos-recover-recommendation-title rec) "Task 3"))
        ;; Alternatives strictly bounded to <= 5 and exclude current ONE MOVE
        (should (= (length alts) 5))
        (should-not (seq-some (lambda (a) (equal (my/lifeos-recover-alternative-title a) "Task 3"))
                              alts))))))

(ert-deftest my/lifeos-recover-overrides-work-mode-capacity-protected-and-rollover ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((deep-long (my/lifeos-recover-test--task
                       "t-deep" "Deep essay" :minutes 90 :work-mode "Deep" :priority "A"))
           (shallow-short (my/lifeos-recover-test--task
                           "t-shallow" "Reply email" :minutes 20 :work-mode "Shallow" :priority "C"))
           (prot-task (my/lifeos-recover-test--task
                       "t-prot" "Submit form" :minutes 25 :work-mode "Shallow" :priority "D"
                       :project-id "proj-1" :project-title "Grant")))
      ;; Set capacity to 30m and work mode to Shallow
      (my/lifeos-recover-set-override :remaining-minutes 30 :work-mode "Shallow")
      (let ((snap1 (my/lifeos-recover-build-snapshot
                    :analysis (list :all-records (list deep-long shallow-short prot-task)
                                    :edges nil :projects nil)
                    :intentions (list (list :name "Admin" :target 60 :actual 10
                                            :target-remaining 50
                                            :matching-ids '("t-shallow")))
                    :inbox-items :none)))
        ;; Deep 90m task does not fit in 30m; shallow task with intention deficit wins
        (should (equal (my/lifeos-recover-recommendation-title
                        (my/lifeos-recover-snapshot-recommendation snap1))
                       "Reply email")))
      ;; Protect outcome "Grant" -> promotes prot-task above shallow-short
      (my/lifeos-recover-set-override :remaining-minutes 30 :work-mode "Shallow"
                                      :protected-outcome '(:id "proj-1" :title "Grant"))
      (let ((snap2 (my/lifeos-recover-build-snapshot
                    :analysis (list :all-records (list deep-long shallow-short prot-task)
                                    :edges nil :projects nil)
                    :intentions :none :inbox-items :none)))
        (should (equal (my/lifeos-recover-recommendation-title
                        (my/lifeos-recover-snapshot-recommendation snap2))
                       "Submit form")))
      ;; Local-day rollover: next day excludes prior day's override
      (let ((my/lifeos-recover--now-function
             (lambda () (my/lifeos-recover-test--time "2026-11-29" "09:00"))))
        (should (null (my/lifeos-recover-get-override)))
        (let ((snap3 (my/lifeos-recover-build-snapshot
                      :analysis (list :all-records (list deep-long shallow-short prot-task)
                                      :edges nil :projects nil)
                      :intentions :none :inbox-items :none)))
          (should (null (my/lifeos-recover-snapshot-override snap3)))
          (should (equal (my/lifeos-recover-recommendation-title
                          (my/lifeos-recover-snapshot-recommendation snap3))
                         "Deep essay")))))))

;;; 6.2 Local fallbacks for unavailable solver and incomplete metadata

(ert-deftest my/lifeos-recover-local-fallback-and-nonblocking-incomplete-metadata ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((ready (my/lifeos-recover-test--task "t-ok" "Ready task" :minutes 25))
           (broken (list :id "t-bad" :title "Broken task" :state "TODO"
                         :eligible nil :executable t :minutes nil
                         :diagnostics (list (list :severity 'error
                                                  :message "EFFORT missing"))))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list broken ready) :edges nil :projects nil)
                  :calendar-status "UNKNOWN"
                  :intentions :none :inbox-items :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap))
            (ev (my/lifeos-recover-snapshot-evidence snap)))
        (should (eq (my/lifeos-recover-evidence-state ev) 'local-only))
        (should (equal (my/lifeos-recover-recommendation-title rec) "Ready task"))
        (should (eq (my/lifeos-recover-recommendation-provenance rec) 'local-heuristic))
        (should (string-match-p "not solver-proved"
                                (my/lifeos-recover-recommendation-unproved-note rec)))))))

(ert-deftest my/lifeos-recover-safe-bounded-fallbacks-when-no-task-fits ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    ;; Fallback 1: inbox item when no ready tasks exist
    (let ((snap (my/lifeos-recover-build-snapshot
                 :analysis (list :all-records nil :edges nil :projects nil)
                 :inbox-items (list (list :id "inb-1" :title "Triage receipt"))
                 :intentions :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (should (= (my/lifeos-recover-recommendation-tier rec) 6))
        (should (eq (plist-get (my/lifeos-recover-recommendation-item-data rec)
                               :fallback-kind)
                    'inbox))))
    ;; Fallback 2: smallest blocking metadata repair when only broken task exists
    (let* ((broken (list :id "t-bad" :title "Unestimated task" :state "TODO"
                         :eligible nil :executable t :minutes nil
                         :diagnostics (list (list :severity 'error
                                                  :message "EFFORT missing"))))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list broken) :edges nil :projects nil)
                  :inbox-items :none :intentions :none)))
      (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
        (should (= (my/lifeos-recover-recommendation-tier rec) 6))
        (should (eq (plist-get (my/lifeos-recover-recommendation-item-data rec)
                               :fallback-kind)
                    'metadata-repair))
        (should (string-match-p "Unestimated task"
                                (my/lifeos-recover-recommendation-title rec)))))))

;;; 6.7 Prep/leave countdown, unknowns, bare-overdue, no-known-deadlines, single-pane [Back]

(ert-deftest my/lifeos-recover-prep-leave-countdown-and-unknowns ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    ;; Wireframe exact example: 15:00 appt, 30 travel, 10 margin, 15 prep -> leave 14:20, prep 14:05 (35m)
    (let* ((appt-start (my/lifeos-recover-test--minute "2026-11-28" "15:00"))
           (appt-end (my/lifeos-recover-test--minute "2026-11-28" "16:00"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records nil :edges nil :projects nil)
                  :calendar-events (list (list :id "ev1" :title "Lab meeting"
                                               :start appt-start :end appt-end
                                               :attendance "in-person"
                                               :travel-minutes 30 :margin-minutes 10
                                               :prep-minutes 15
                                               :checklist '("Bring badge")))
                  :calendar-status "CURRENT"
                  :intentions :none :inbox-items :none))
           (tr (my/lifeos-recover-snapshot-transition snap)))
      (should tr)
      (should (equal (my/lifeos-recover--format-clock
                      (my/lifeos-recover-transition-leave-by tr))
                     "14:20"))
      (should (equal (my/lifeos-recover--format-clock
                      (my/lifeos-recover-transition-start-prep tr))
                     "14:05"))
      (should (= (my/lifeos-recover-transition-minutes-until-prep tr) 35))
      (should (null (my/lifeos-recover-transition-unknowns tr))))
    ;; Missing travel + stale calendar -> explicit unknowns
    (let* ((appt-start (my/lifeos-recover-test--minute "2026-11-28" "15:00"))
           (appt-end (my/lifeos-recover-test--minute "2026-11-28" "16:00"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records nil :edges nil :projects nil)
                  :calendar-events (list (list :id "ev2" :title "Dentist"
                                               :start appt-start :end appt-end))
                  :calendar-status "STALE"
                  :intentions :none :inbox-items :none))
           (tr (my/lifeos-recover-snapshot-transition snap)))
      (should (null (my/lifeos-recover-transition-leave-by tr)))
      (should (seq-some (lambda (u) (string-match-p "Travel time unknown" u))
                        (my/lifeos-recover-transition-unknowns tr)))
      (should (seq-some (lambda (u) (string-match-p "STALE" u))
                        (my/lifeos-recover-transition-unknowns tr))))))

(ert-deftest my/lifeos-recover-no-known-deadlines-empty-state ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((t1 (my/lifeos-recover-test--task "t1" "Read paper"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list t1) :edges nil :projects nil)
                  :intentions :none :inbox-items :none)))
      (should-not (my/lifeos-recover-snapshot-has-known-deadlines-p snap))
      (my/lifeos-recover snap)
      (with-current-buffer my/lifeos-recover-buffer-name
        (let ((text (buffer-string)))
          (should (string-match-p "No known deadlines" text))
          (should-not (string-match-p "nothing urgent" text)))))))

(ert-deftest my/lifeos-recover-single-pane-back-restores-item-and-scroll ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((t1 (my/lifeos-recover-test--task "t1" "Task one"))
           (overdue (my/lifeos-recover-test--task "ov1" "Old task" :deadline "<2026-11-10 Tue>"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list t1 overdue) :edges nil :projects nil)
                  :intentions :none :inbox-items :none)))
      (delete-other-windows)
      (my/lifeos-recover snap)
      ;; Single-pane by default: never auto-splits on entry
      (should (= (length (window-list)) 1))
      (set-buffer my/lifeos-recover-buffer-name)
      ;; Move to the Past due decision row
      (goto-char (my/lifeos-recover--find-item-position "decision:past-due:ov1"))
      (let ((saved-item (my/lifeos-recover--current-item-id))
            (saved-pt (point))
            (saved-win-start (window-start (selected-window))))
        (should (equal saved-item "decision:past-due:ov1"))
        ;; Open detail in place (default display-buffer action)
        (my/lifeos-recover-inspect-at-point)
        (should (equal (buffer-name) my/lifeos-recover-detail-buffer-name))
        (should (string-match-p "\\[Back\\]" (buffer-string)))
        ;; Return via [Back]
        (my/lifeos-recover-back)
        (should (equal (buffer-name) my/lifeos-recover-buffer-name))
        (should (equal (my/lifeos-recover--current-item-id) saved-item))
        (should (= (point) saved-pt))
        (should (= (window-start (selected-window)) saved-win-start))))))

;;; 6.3 Replan from now: overruns, missed blocks, capacity, mode, urgent, protected conflicts, no-longer-fits

(ert-deftest my/lifeos-replan-overrun-missed-capacity-mode-urgent-and-unfitting ()
  (my/lifeos-recover-test-env "2026-11-28" "13:00"
    (let* ((past-s (my/lifeos-recover-test--minute "2026-11-28" "10:00"))
           (past-e (my/lifeos-recover-test--minute "2026-11-28" "11:00"))
           (cal-s (my/lifeos-recover-test--minute "2026-11-28" "15:00"))
           (cal-e (my/lifeos-recover-test--minute "2026-11-28" "16:00"))
           (t-deep (my/lifeos-recover-test--task
                    "t-deep" "Deep coding" :minutes 90 :work-mode "Deep"
                    :deadline "<2026-11-28 Sat 18:00>"))
           (t-shallow (my/lifeos-recover-test--task
                       "t-shallow" "Shallow admin" :minutes 30 :work-mode "Shallow"))
           (urgent (my/lifeos-recover-test--task
                    "t-urg" "Urgent outage fix" :minutes 30 :work-mode "Shallow" :priority "A"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list t-deep t-shallow) :edges nil :projects nil)
                  :calendar-events (list (list :id "past-ev" :title "Morning standup"
                                               :start past-s :end past-e)
                                         (list :id "future-ev" :title "Client call"
                                               :start cal-s :end cal-e))
                  :intentions :none :inbox-items :none))
           (disruption (my/lifeos-replan-make-disruption
                        :overrun-minutes 30
                        :remaining-minutes 60
                        :work-mode "Shallow"
                        :urgent-tasks (list urgent)))
           (preview (my/lifeos-replan-build-preview snap disruption)))
      ;; Horizon starts at 13:00; 30m overrun pushes effective start to 13:30
      (should (= (my/lifeos-replan-preview-horizon-start preview)
                 (my/lifeos-recover-test--minute "2026-11-28" "13:00")))
      (should (= (my/lifeos-replan-preview-effective-start preview)
                 (my/lifeos-recover-test--minute "2026-11-28" "13:30")))
      ;; Elapsed history preserved
      (should (= (length (my/lifeos-replan-preview-elapsed-history preview)) 1))
      ;; No placed block begins before effective start 13:30
      (dolist (blk (my/lifeos-replan-preview-placed-blocks preview))
        (should (>= (my/lifeos-recover-plan-block-start blk)
                    (my/lifeos-replan-preview-effective-start preview))))
      ;; Urgent + shallow fit in 60m; 90m deep task due today no longer fits
      (let ((cons-data (my/lifeos-replan-preview-consequences preview)))
        (should (seq-some (lambda (x) (equal (plist-get x :source-id) "t-urg"))
                          (plist-get cons-data :moved)))
        (should (seq-some (lambda (x) (equal (plist-get x :source-id) "t-shallow"))
                          (plist-get cons-data :moved)))
        (should (seq-some (lambda (x) (equal (plist-get x :source-id) "t-deep"))
                          (plist-get cons-data :no-longer-fits)))
        (should (eq (my/lifeos-replan-preview-feasibility-state preview) 'local-only))))))

(ert-deftest my/lifeos-replan-protected-conflict-and-multi-candidate-outcome ()
  (my/lifeos-recover-test-env "2026-11-28" "13:00"
    ;; Case A: Protected outcome with 2 candidate tasks preserves sufficient fitting work
    ;; without requiring all siblings to be fixed
    (let* ((cand1 (my/lifeos-recover-test--task
                   "o-1" "Draft intro" :minutes 30 :project-id "p-out" :project-title "Thesis"))
           (cand2 (my/lifeos-recover-test--task
                   "o-2" "Draft appendix" :minutes 60 :project-id "p-out" :project-title "Thesis"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list cand1 cand2) :edges nil :projects nil)
                  :intentions :none :inbox-items :none))
           (preview (my/lifeos-replan-build-preview
                     snap
                     (my/lifeos-replan-make-disruption :remaining-minutes 45)
                     (my/lifeos-replan-make-protections
                      :protected-outcome '(:id "p-out" :title "Thesis")))))
      (should (null (my/lifeos-replan-preview-protected-conflicts preview)))
      (should (seq-some (lambda (b) (equal (my/lifeos-recover-plan-block-source-id b) "o-1"))
                        (my/lifeos-replan-preview-placed-blocks preview)))
      ;; Sibling o-2 deferred cleanly, not treated as a protected conflict
      (should (seq-some (lambda (x) (equal (plist-get x :source-id) "o-2"))
                        (plist-get (my/lifeos-replan-preview-consequences preview) :deferred))))
    ;; Case B: Protected outcome cannot fit in remaining capacity -> explicit conflict blocks acceptance
    (let* ((heavy (my/lifeos-recover-test--task
                   "o-big" "Full experiment" :minutes 120 :project-id "p-big" :project-title "Lab"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list heavy) :edges nil :projects nil)
                  :intentions :none :inbox-items :none))
           (preview (my/lifeos-replan-build-preview
                     snap
                     (my/lifeos-replan-make-disruption :remaining-minutes 30)
                     (my/lifeos-replan-make-protections
                      :protected-outcome '(:id "p-big" :title "Lab")))))
      (should (my/lifeos-replan-preview-protected-conflicts preview))
      (my/lifeos-replan-show-review preview)
      (should-not (car (my/lifeos-replan-can-accept-p preview))))))

(ert-deftest my/lifeos-replan-metadata-blocked-fallback ()
  (my/lifeos-recover-test-env "2026-11-28" "13:00"
    (let* ((broken (list :id "b1" :title "Mystery task" :state "TODO"
                         :eligible nil :executable t :minutes nil))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list broken) :edges nil :projects nil)
                  :intentions :none :inbox-items :none))
           (preview (my/lifeos-replan-build-preview snap (my/lifeos-replan-make-disruption))))
      (should (my/lifeos-replan-preview-metadata-blocked-p preview))
      (should (eq (plist-get (my/lifeos-replan-preview-fallback-action preview) :kind)
                  'metadata-repair))
      (my/lifeos-replan-show-review preview)
      (should-not (car (my/lifeos-replan-can-accept-p preview))))))

;;; 6.4 Transaction tests: read-only preview/cancel, review gate, stale gate, no Org writes

(ert-deftest my/lifeos-replan-transaction-guards-and-read-only-cancel ()
  (my/lifeos-recover-test-env "2026-11-28" "13:00"
    (let* ((temp-dir (make-temp-file "lifeos-recover-tx-" t))
           (planning-file (expand-file-name "planning.org" temp-dir))
           (original-org "* Recurring defaults\n** Availability\n| Day | Start | End | Modes |\n| Saturday | 09:00 | 18:00 | Deep, Shallow |\n"))
      (unwind-protect
          (progn
            (with-temp-file planning-file (insert original-org))
            (let* ((org-directory temp-dir)
                   (t1 (my/lifeos-recover-test--task "t1" "Write tests" :minutes 30))
                   (snap (my/lifeos-recover-build-snapshot
                          :analysis (list :all-records (list t1) :edges nil :projects nil)
                          :intentions :none :inbox-items :none))
                   (preview (my/lifeos-replan-build-preview
                             snap
                             (my/lifeos-replan-make-disruption :remaining-minutes 45))))
              ;; 1. Unreviewed preview cannot be accepted
              (should-not (car (my/lifeos-replan-can-accept-p preview)))
              (should-error (my/lifeos-replan-accept preview))
              ;; 2. Cancel leaves overrides and Org untouched
              (my/lifeos-replan-show-review preview)
              (should (car (my/lifeos-replan-can-accept-p preview)))
              (my/lifeos-replan-cancel preview)
              (should (null (my/lifeos-recover-get-override)))
              ;; 3. Stale source blocks acceptance
              (let ((preview2 (my/lifeos-replan-build-preview
                               snap
                               (my/lifeos-replan-make-disruption :remaining-minutes 45))))
                (my/lifeos-replan-show-review preview2)
                (my/lifeos-recover-mark-stale "Org edited")
                (should-not (car (my/lifeos-replan-can-accept-p preview2)))
                (should-error (my/lifeos-replan-accept preview2)))
              ;; 4. Fresh reviewed acceptance via built-in adapter writes ONLY ephemeral override
              (let* ((snap-fresh (my/lifeos-recover-build-snapshot
                                  :analysis (list :all-records (list t1) :edges nil :projects nil)
                                  :intentions :none :inbox-items :none))
                     (preview3 (my/lifeos-replan-build-preview
                                snap-fresh
                                (my/lifeos-replan-make-disruption :remaining-minutes 45))))
                (my/lifeos-replan-show-review preview3)
                (let ((res (my/lifeos-replan-accept preview3)))
                  (should (plist-get res :accepted-p))
                  (should (eq (plist-get res :mode) 'ephemeral-session-override))
                  (should-not (plist-get res :authoritative-plan-written-p))
                  (should (= (my/lifeos-recover-override-remaining-minutes
                              (my/lifeos-recover-get-override))
                             45))))
              ;; planning.org is byte-for-byte unchanged (no synthetic schedule written)
              (with-temp-buffer
                (insert-file-contents planning-file)
                (should (equal (buffer-string) original-org)))))
        (delete-directory temp-dir t)))))

;;; 6.5 Async & staleness guards

(ert-deftest my/lifeos-recover-async-stale-response-cannot-replace-current-snapshot ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((t1 (my/lifeos-recover-test--task "t1" "Local first" :minutes 20))
           (t2 (my/lifeos-recover-test--task "t2" "Solver pick" :minutes 20))
           (snap1 (my/lifeos-recover-build-snapshot
                   :analysis (list :all-records (list t1 t2) :edges nil :projects nil)
                   :intentions :none :inbox-items :none))
           (req1 (my/lifeos-recover-register-async-request snap1 "req-old"))
           (s-start (my/lifeos-recover-test--minute "2026-11-28" "13:30"))
           (s-end (my/lifeos-recover-test--minute "2026-11-28" "13:50"))
           (solver-res `((requestId . "req-old")
                         (baseline . ((feasibility . "PROVEN FEASIBLE")
                                      (placements . (((taskId . "t2")
                                                      (start . ,s-start)
                                                      (end . ,s-end))))))))
           ;; Build newer snapshot snap2
           (snap2 (my/lifeos-recover-build-snapshot
                   :analysis (list :all-records (list t1 t2) :edges nil :projects nil)
                   :intentions :none :inbox-items :none))
           (req2 (my/lifeos-recover-register-async-request snap2 "req-new")))
      ;; Late response for snap1 / req-old is rejected
      (should-not (my/lifeos-recover-apply-async-evidence
                   (my/lifeos-recover-snapshot-id snap1) req1 solver-res))
      ;; Superseded request ID for snap2 is rejected
      (should-not (my/lifeos-recover-apply-async-evidence
                   (my/lifeos-recover-snapshot-id snap2) "req-old" solver-res))
      ;; Mismatched source fingerprint is rejected
      (should-not (my/lifeos-recover-apply-async-evidence
                   (my/lifeos-recover-snapshot-id snap2) req2 solver-res nil "wrong-fp"))
      ;; Matching current snapshot + request ID is accepted
      (should (my/lifeos-recover-apply-async-evidence
               (my/lifeos-recover-snapshot-id snap2) req2 solver-res nil
               (my/lifeos-recover-snapshot-source-fingerprint snap2)))
      (should (eq (my/lifeos-recover-evidence-state
                   (my/lifeos-recover-snapshot-evidence snap2))
                  'current))
      (should (equal (my/lifeos-recover-recommendation-title
                      (my/lifeos-recover-snapshot-recommendation snap2))
                     "Solver pick")))))

;;; 5.4 & 6.6 Shared plan-adapter conformance & schedule-draft integration

(defun my/lifeos-recover-test--run-adapter-conformance (adapter)
  "Shared conformance assertions for any `my/lifeos-plan-adapter' ADAPTER."
  (should (my/lifeos-plan-adapter-p adapter))
  (should (funcall (my/lifeos-plan-adapter-available-fn adapter)))
  (let* ((t1 (my/lifeos-recover-test--task "t-conf" "Conformance task" :minutes 30))
         (snap (my/lifeos-recover-build-snapshot
                :analysis (list :all-records (list t1) :edges nil :projects nil)
                :adapter adapter
                :intentions :none :inbox-items :none))
         (preview (my/lifeos-replan-build-preview
                   snap (my/lifeos-replan-make-disruption :remaining-minutes 60)
                   nil adapter)))
    (should (eq (my/lifeos-recover-snapshot-adapter-name snap)
                (my/lifeos-plan-adapter-name adapter)))
    (should-not (car (my/lifeos-replan-can-accept-p preview)))
    (my/lifeos-replan-show-review preview)
    (should (car (my/lifeos-replan-can-accept-p preview)))
    (let ((res (my/lifeos-replan-accept preview t adapter)))
      (should (plist-get res :accepted-p)))))

(ert-deftest my/lifeos-recover-plan-adapter-conformance-both-providers ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    ;; 1. Built-in adapter conformance
    (my/lifeos-recover-test--run-adapter-conformance my/lifeos-plan-builtin-adapter)
    ;; 2. Schedule-draft adapter conformance with mock provider
    (let* ((delegated nil)
           (acc-s (my/lifeos-recover-test--minute "2026-11-28" "13:00"))
           (acc-e (my/lifeos-recover-test--minute "2026-11-28" "14:00"))
           (prop-s (my/lifeos-recover-test--minute "2026-11-28" "15:00"))
           (prop-e (my/lifeos-recover-test--minute "2026-11-28" "15:30"))
           (my/lifeos-schedule-draft-provider
            (list :available-fn (lambda () t)
                  :parse-plan-fn
                  (lambda ()
                    (list :present-p t :valid-p t :fingerprint "draft-fp-1"
                          :blocks (list (list :id "acc-1" :kind 'task
                                              :source-id "t-acc" :task-id "t-acc"
                                              :title "Accepted block work"
                                              :start acc-s :end acc-e :minutes 60))))
                  :active-candidate-fn
                  (lambda ()
                    (list :blocks (list (list :id "prop-1" :kind 'task
                                              :source-id "t-prop" :task-id "t-prop"
                                              :title "Proposed draft work"
                                              :start prop-s :end prop-e :minutes 30))))
                  :accept-fn
                  (lambda (_snap _payload _allow-risk)
                    (setq delegated t)
                    (list :message "Delegated to guarded schedule-draft transaction")))))
      (my/lifeos-recover-test--run-adapter-conformance my/lifeos-plan-schedule-draft-adapter)
      (should delegated)
      ;; Verify Recover honors current accepted block (Tier 3) and keeps proposed non-authoritative
      (let* ((t-acc (my/lifeos-recover-test--task "t-acc" "Accepted block work" :minutes 60))
             (t-prop (my/lifeos-recover-test--task "t-prop" "Proposed draft work" :minutes 30))
             (snap (my/lifeos-recover-build-snapshot
                    :analysis (list :all-records (list t-acc t-prop) :edges nil :projects nil)
                    :adapter my/lifeos-plan-schedule-draft-adapter
                    :intentions :none :inbox-items :none)))
        (should (= (length (my/lifeos-recover-snapshot-accepted-blocks snap)) 1))
        (should (= (length (my/lifeos-recover-snapshot-proposed-blocks snap)) 1))
        (should (my/lifeos-recover-plan-block-authoritative-p
                 (car (my/lifeos-recover-snapshot-accepted-blocks snap))))
        (should-not (my/lifeos-recover-plan-block-authoritative-p
                     (car (my/lifeos-recover-snapshot-proposed-blocks snap))))
        (let ((rec (my/lifeos-recover-snapshot-recommendation snap)))
          (should (= (my/lifeos-recover-recommendation-tier rec) 3))
          (should (eq (my/lifeos-recover-recommendation-kind rec) 'accepted-block))
          (should (eq (my/lifeos-recover-recommendation-provenance rec) 'accepted-plan)))
        ;; Verify Replan discards obsolete unprotected future proposed block
        (let ((preview (my/lifeos-replan-build-preview
                        snap (my/lifeos-replan-make-disruption) nil
                        my/lifeos-plan-schedule-draft-adapter)))
          (should (= (length (my/lifeos-replan-preview-discarded-proposals preview)) 1)))))))

;;; 6.8 Explicit display-buffer layout, toggle/reuse, wrapping, and keybinding verification

(ert-deftest my/lifeos-recover-two-screen-layout-and-keybindings ()
  (my/lifeos-recover-test-env "2026-11-28" "13:30"
    (let* ((t1 (my/lifeos-recover-test--task "t1" "A very long task title that should wrap cleanly"))
           (snap (my/lifeos-recover-build-snapshot
                  :analysis (list :all-records (list t1) :edges nil :projects nil)
                  :intentions :none :inbox-items :none)))
      (delete-other-windows)
      ;; 1. Opening Recover never auto-splits the frame behind the user's back
      (my/lifeos-recover snap)
      (should (= (length (window-list)) 1))
      (with-current-buffer my/lifeos-recover-buffer-name
        (should-not truncate-lines)
        (should word-wrap)
        (should (string-match-p "13:30" (buffer-string))))
      ;; 2. Explicit toggle opens side-by-side detail pane via display-buffer
      (set-buffer my/lifeos-recover-buffer-name)
      (my/lifeos-recover-toggle-detail)
      (should (= (length (window-list)) 2))
      (should (my/lifeos-recover--separate-detail-window))
      ;; 3. Subsequent detail action reuses the visible detail window in place
      (let ((det-win (my/lifeos-recover--separate-detail-window)))
        (my/lifeos-recover-show-ready-work)
        (should (= (length (window-list)) 2))
        (should (eq (my/lifeos-recover--separate-detail-window) det-win))
        ;; 4. [Back] when overview is already visible closes detail and focuses overview
        (with-current-buffer my/lifeos-recover-detail-buffer-name
          (my/lifeos-recover-back))
        (should (= (length (window-list)) 1))
        (should (equal (buffer-name) my/lifeos-recover-buffer-name)))
      ;; 5. Toggle open then toggle closed cleanly
      (my/lifeos-recover-toggle-detail)
      (should (= (length (window-list)) 2))
      (my/lifeos-recover-toggle-detail)
      (should (= (length (window-list)) 1)))
    ;; Verify advertised keybindings against loaded config (`keys/global.el`)
    (let ((global-keys (expand-file-name "../keys/global.el"
                                         my/lifeos-recover-test-directory)))
      (should (file-readable-p global-keys))
      (with-temp-buffer
        (insert-file-contents global-keys)
        (let ((src (buffer-string)))
          (should (string-match-p "\"C-c t\"[[:space:]]+#'my/lifeos-recover" src))
          (should (string-match-p "\"C-c g\"[[:space:]]+#'my/lifeos-agenda" src))))
      (should (commandp 'my/lifeos-recover))
      (should (commandp 'my/lifeos-recover-toggle-detail))
      (should (commandp 'my/lifeos-replan-from-now))
      (should (commandp 'my/lifeos-recover-check-in)))))

(provide 'lifeos-recover-test)
;;; lifeos-recover-test.el ends here
