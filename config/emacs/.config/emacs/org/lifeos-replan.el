;; -*- lexical-binding: t -*-
;;; org/lifeos-replan.el --- On-demand Replan from now recovery workflow

;;; Commentary:

;; Implements the secondary, on-demand `Replan from now' workflow:
;; - Guided disruption capture (completed/skipped, overrun, reduced capacity,
;;   changed work mode, urgent arrivals) as pure scenario inputs.
;; - Future-only horizon starting at the captured current minute, preserving
;;   elapsed history and discarding obsolete unprotected future proposals.
;; - Fixed commitment, protected accepted block, and single protected-outcome
;;   preservation with explicit protected-set conflict reporting.
;; - Coordinator/solver-backed recovery with deterministic local-only fallback
;;   and bounded metadata-repair fallback when safe regeneration is blocked.
;; - Consequence model (stayed, moved, deferred, no-longer-fits + deadline,
;;   capacity, intention, and protection effects).
;; - Mandatory consequence review before acceptance, blocking acceptance when
;;   unreviewed, conflicting, or stale.
;; - Explicit accept/cancel via the active `my/lifeos-plan-adapter'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'lifeos-recover)

;;; Variables & hooks

(defconst my/lifeos-replan-buffer-name "*LifeOS Replan Review*"
  "Name of the read-only consequence review buffer for `Replan from now'.")

(defvar my/lifeos-replan-solver-function nil
  "Optional coordinator/solver recovery function `(lambda (scenario) ...)'.
When non-nil and returning a valid plist with `:status 'ok' and `:placements',
recovery uses solver-backed placements; on nil or error, degrades cleanly to
deterministic local-only recovery.")

(defvar my/lifeos-replan--active-preview nil
  "Currently open `my/lifeos-replan-preview', or nil.")

(defvar-local my/lifeos-replan--buffer-preview nil
  "Preview struct rendered in the current `*LifeOS Replan Review*' buffer.")

;;; Data structures

(cl-defstruct (my/lifeos-replan-disruption
               (:constructor my/lifeos-replan-make-disruption))
  "Captured disruption scenario inputs (never retroactive Org edits)."
  completed-ids skipped-ids overrun-minutes remaining-minutes
  work-mode urgent-tasks notes)

(cl-defstruct (my/lifeos-replan-protections
               (:constructor my/lifeos-replan-make-protections))
  "User-selected protections for the remainder of today."
  protected-block-ids protected-outcome)

(cl-defstruct (my/lifeos-replan-preview
               (:constructor my/lifeos-replan-make-preview))
  "Read-only recovery preview requiring review before explicit acceptance."
  id snapshot snapshot-id source-fingerprint adapter-name
  horizon-start effective-start date
  disruption protections scenario
  elapsed-history discarded-proposals
  fixed-blocks kept-blocks placed-blocks
  protected-conflicts metadata-blocked-p fallback-action
  feasibility-state provenance evidence-note
  consequences reviewed-p cancelled-p accepted-p)

;;; Interval helpers

(defun my/lifeos-replan--intervals-overlap-p (s1 e1 s2 e2)
  "Return non-nil when half-open intervals [S1, E1) and [S2, E2) overlap."
  (and (< s1 e2) (< s2 e1)))

(defun my/lifeos-replan--subtract-interval (windows start end)
  "Subtract [START, END) from availability WINDOWS."
  (let (next)
    (dolist (w windows)
      (let ((ws (plist-get w :start))
            (we (plist-get w :end))
            (modes (plist-get w :modes)))
        (if (or (<= we start) (<= end ws))
            (push w next)
          (when (< ws start)
            (push (list :start ws :end start :modes modes) next))
          (when (< end we)
            (push (list :start end :end we :modes modes) next)))))
    (sort next (lambda (a b) (< (plist-get a :start) (plist-get b :start))))))

(defun my/lifeos-replan--find-slot (windows duration &optional mode preferred-mode)
  "Find earliest slot of DURATION minutes in WINDOWS.
Prefers windows supporting PREFERRED-MODE or MODE; falls back to any window
that fits if no mode-specific window is available (flagged via `:mode-match')."
  (let ((match-fn
         (lambda (require-mode)
           (seq-some
            (lambda (w)
              (let ((ws (plist-get w :start))
                    (we (plist-get w :end))
                    (modes (plist-get w :modes)))
                (when (and (>= (- we ws) duration)
                           (or (not require-mode)
                               (null modes)
                               (and preferred-mode (member preferred-mode modes))
                               (and mode (member mode modes))))
                  (list :start ws :end (+ ws duration) :mode-match require-mode))))
            windows))))
    (or (and (or preferred-mode mode) (funcall match-fn t))
        (funcall match-fn nil))))

(defun my/lifeos-replan--total-window-minutes (windows)
  "Return total minutes across WINDOWS."
  (seq-reduce (lambda (acc w)
                (+ acc (max 0 (- (plist-get w :end) (plist-get w :start)))))
              windows 0))

;;; Scenario construction (Tasks 4.2, 4.3)

(defun my/lifeos-replan--classify-elapsed (snapshot now-minute)
  "Return elapsed/missed blocks whose interval ended or started before NOW-MINUTE."
  (let (history)
    (dolist (blk (append (my/lifeos-recover-snapshot-fixed-blocks snapshot)
                         (my/lifeos-recover-snapshot-accepted-blocks snapshot)))
      (let ((start (my/lifeos-recover-plan-block-start blk))
            (end (my/lifeos-recover-plan-block-end blk)))
        (cond
         ((<= end now-minute)
          (push (list :status 'elapsed :block blk
                      :title (my/lifeos-recover-plan-block-title blk)
                      :start start :end end)
                history))
         ((and (< start now-minute) (> end now-minute))
          (push (list :status 'in-progress :block blk
                      :title (my/lifeos-recover-plan-block-title blk)
                      :start start :end end)
                history)))))
    (nreverse history)))

(defun my/lifeos-replan--remaining-windows (snapshot effective-start remaining-cap)
  "Compute future availability windows starting at EFFECTIVE-START, capped by REMAINING-CAP."
  (let* ((base (my/lifeos-recover-snapshot-availability-windows snapshot))
         (date (my/lifeos-recover-snapshot-date snapshot))
         (day-end (cdr (my/lifeos-recover--day-bounds date)))
         (clipped nil))
    (dolist (w base)
      (let ((ws (max (plist-get w :start) effective-start))
            (we (min (plist-get w :end) day-end)))
        (when (< ws we)
          (push (list :start ws :end we :modes (plist-get w :modes)) clipped))))
    (setq clipped (sort clipped (lambda (a b) (< (plist-get a :start)
                                                 (plist-get b :start)))))
    ;; If no windows exist yet (e.g., fixture provided capacity override without planning.org),
    ;; synthesize a bounded future window from effective-start using remaining-cap.
    (when (and (null clipped) (numberp remaining-cap) (> remaining-cap 0))
      (let ((end (min day-end (+ effective-start remaining-cap))))
        (when (< effective-start end)
          (setq clipped (list (list :start effective-start :end end
                                    :modes my/lifeos-work-mode-values)))
          ;; Still subtract future fixed blocks
          (dolist (blk (my/lifeos-recover-snapshot-fixed-blocks snapshot))
            (when (> (my/lifeos-recover-plan-block-end blk) effective-start)
              (setq clipped (my/lifeos-replan--subtract-interval
                             clipped
                             (my/lifeos-recover-plan-block-start blk)
                             (my/lifeos-recover-plan-block-end blk))))))))
    ;; Enforce explicit reduced-capacity ceiling across future windows
    (if (and (numberp remaining-cap) (>= remaining-cap 0))
        (let ((left remaining-cap)
              capped)
          (dolist (w clipped)
            (when (> left 0)
              (let* ((ws (plist-get w :start))
                     (we (plist-get w :end))
                     (len (- we ws))
                     (take (min len left)))
                (when (> take 0)
                  (push (list :start ws :end (+ ws take) :modes (plist-get w :modes))
                        capped)
                  (setq left (- left take))))))
          (nreverse capped))
      clipped)))

(defun my/lifeos-replan--task-advances-outcome-p (task outcome)
  "Return non-nil when TASK advances protected OUTCOME."
  (when outcome
    (let ((oid (plist-get outcome :id))
          (otitle (plist-get outcome :title)))
      (or (and oid (equal (plist-get task :id) oid))
          (and oid (equal (plist-get task :project-id) oid))
          (and otitle (equal (plist-get task :title) otitle))
          (and otitle (equal (plist-get task :project-title) otitle))))))

;;; Core recovery engine (Tasks 4.2, 4.3, 4.4, 4.5)

(defun my/lifeos-replan-build-preview (snapshot disruption &optional protections adapter)
  "Build a read-only `my/lifeos-replan-preview' from SNAPSHOT, DISRUPTION, and PROTECTIONS.
Never writes Org files or changes accepted plans."
  (let* ((plan-adapter (or adapter (my/lifeos-plan-active-adapter)))
         (protections (or protections (my/lifeos-replan-make-protections)))
         (disruption (or disruption (my/lifeos-replan-make-disruption)))
         (now-min (my/lifeos-recover-snapshot-now-minute snapshot))
         (overrun (max 0 (or (my/lifeos-replan-disruption-overrun-minutes disruption) 0)))
         (effective-start (+ now-min overrun))
         (date (my/lifeos-recover-snapshot-date snapshot))
         (completed-ids (my/lifeos-replan-disruption-completed-ids disruption))
         (skipped-ids (my/lifeos-replan-disruption-skipped-ids disruption))
         (urgent-tasks (my/lifeos-replan-disruption-urgent-tasks disruption))
         (pref-mode (or (my/lifeos-replan-disruption-work-mode disruption)
                        (and (my/lifeos-recover-snapshot-override snapshot)
                             (my/lifeos-recover-override-work-mode
                              (my/lifeos-recover-snapshot-override snapshot)))))
         (remaining-cap (my/lifeos-replan-disruption-remaining-minutes disruption))
         (protected-block-ids (my/lifeos-replan-protections-protected-block-ids protections))
         (protected-outcome (my/lifeos-replan-protections-protected-outcome protections))
         (scenario (funcall (my/lifeos-plan-adapter-build-scenario-fn plan-adapter)
                            snapshot
                            (list :completed-ids completed-ids
                                  :skipped-ids skipped-ids
                                  :overrun-minutes overrun
                                  :remaining-minutes remaining-cap
                                  :work-mode pref-mode
                                  :urgent-tasks urgent-tasks)
                            (list :protected-block-ids protected-block-ids
                                  :protected-outcome protected-outcome)))
         (elapsed-history (my/lifeos-replan--classify-elapsed snapshot now-min))
         ;; Discard obsolete unprotected future proposed blocks
         (discarded-proposals
          (seq-filter
           (lambda (blk)
             (and (>= (my/lifeos-recover-plan-block-start blk) now-min)
                  (not (member (my/lifeos-recover-plan-block-id blk) protected-block-ids))))
           (my/lifeos-recover-snapshot-proposed-blocks snapshot)))
         (future-fixed
          (seq-filter (lambda (blk)
                        (> (my/lifeos-recover-plan-block-end blk) now-min))
                      (my/lifeos-recover-snapshot-fixed-blocks snapshot)))
         (future-accepted
          (seq-filter (lambda (blk)
                        (and (>= (my/lifeos-recover-plan-block-start blk) now-min)
                             (not (member (my/lifeos-recover-plan-block-source-id blk)
                                          completed-ids))
                             (not (member (my/lifeos-recover-plan-block-source-id blk)
                                          skipped-ids))))
                      (my/lifeos-recover-snapshot-accepted-blocks snapshot)))
         (windows (my/lifeos-replan--remaining-windows snapshot effective-start remaining-cap))
         (initial-usable (my/lifeos-replan--total-window-minutes windows))
         (protected-conflicts nil)
         (kept-blocks nil)
         (placed-blocks nil)
         (stayed nil)
         (moved nil)
         (deferred nil)
         (no-longer-fits nil)
         (handled-source-ids (make-hash-table :test #'equal))
         (prior-accepted-by-source (make-hash-table :test #'equal)))

    ;; Record prior accepted blocks for moved/stayed comparison
    (dolist (blk future-accepted)
      (puthash (my/lifeos-recover-plan-block-source-id blk) blk prior-accepted-by-source))

    ;; Fixed commitments always stay
    (dolist (blk future-fixed)
      (push (list :source-id (my/lifeos-recover-plan-block-source-id blk)
                  :title (my/lifeos-recover-plan-block-title blk)
                  :kind 'fixed
                  :start (my/lifeos-recover-plan-block-start blk)
                  :end (my/lifeos-recover-plan-block-end blk)
                  :minutes (my/lifeos-recover-plan-block-minutes blk)
                  :reason "Fixed commitment preserved")
            stayed))

    ;; Enforce protected accepted flexible blocks (never silently move/drop/relax)
    (let ((protected-blocks
           (seq-filter (lambda (blk)
                         (member (my/lifeos-recover-plan-block-id blk)
                                 protected-block-ids))
                       future-accepted)))
      (dolist (blk protected-blocks)
        (let* ((bs (my/lifeos-recover-plan-block-start blk))
               (be (my/lifeos-recover-plan-block-end blk))
               (title (my/lifeos-recover-plan-block-title blk))
               (sid (my/lifeos-recover-plan-block-source-id blk))
               (overlaps-fixed
                (seq-find (lambda (fx)
                            (my/lifeos-replan--intervals-overlap-p
                             bs be
                             (my/lifeos-recover-plan-block-start fx)
                             (my/lifeos-recover-plan-block-end fx)))
                          future-fixed))
               (overlaps-kept
                (seq-find (lambda (kb)
                            (my/lifeos-replan--intervals-overlap-p
                             bs be
                             (my/lifeos-recover-plan-block-start kb)
                             (my/lifeos-recover-plan-block-end kb)))
                          kept-blocks))
               (before-effective (< bs effective-start))
               (fits-window
                (seq-some (lambda (w)
                            (and (<= (plist-get w :start) bs)
                                 (>= (plist-get w :end) be)))
                          windows)))
          (cond
           (overlaps-fixed
            (push (format "Protected block \"%s\" (%s-%s) conflicts with fixed commitment \"%s\"."
                          title
                          (my/lifeos-recover--format-clock bs)
                          (my/lifeos-recover--format-clock be)
                          (my/lifeos-recover-plan-block-title overlaps-fixed))
                  protected-conflicts))
           (overlaps-kept
            (push (format "Protected block \"%s\" overlaps protected block \"%s\"."
                          title (my/lifeos-recover-plan-block-title overlaps-kept))
                  protected-conflicts))
           ((or before-effective (not fits-window))
            (push (format "Protected block \"%s\" (%s-%s) cannot fit within remaining capacity from %s."
                          title
                          (my/lifeos-recover--format-clock bs)
                          (my/lifeos-recover--format-clock be)
                          (my/lifeos-recover--format-clock effective-start))
                  protected-conflicts))
           (t
            (push blk kept-blocks)
            (puthash sid t handled-source-ids)
            (setq windows (my/lifeos-replan--subtract-interval windows bs be))
            (push (list :source-id sid :title title :kind 'protected-accepted
                        :start bs :end be
                        :minutes (my/lifeos-recover-plan-block-minutes blk)
                        :reason "Protected accepted block retained")
                  stayed))))))

    ;; Build candidate flexible work pool: urgent arrivals + existing actionable tasks + unprotected accepted tasks
    (let* ((edges (my/lifeos-recover-snapshot-edges snapshot))
           (base-tasks (my/lifeos-recover-snapshot-tasks snapshot))
           (all-tasks (append urgent-tasks base-tasks))
           (candidate-tasks nil)
           (metadata-broken nil))
      (dolist (tk all-tasks)
        (let ((id (plist-get tk :id)))
          (unless (or (member id completed-ids)
                      (member id skipped-ids)
                      (gethash id handled-source-ids)
                      (not (member (plist-get tk :state) '("TODO" "NEXT"))))
            (cond
             ;; Blocked by dependency
             ((alist-get id edges nil nil #'equal) nil)
             ;; Missing duration or ineligible metadata
             ((or (not (plist-get tk :eligible))
                  (null (plist-get tk :minutes))
                  (<= (plist-get tk :minutes) 0))
              (push tk metadata-broken))
             ;; Bare overdue items are not auto-scheduled unless urgent or protected
             ((and (my/lifeos-recover--task-bare-overdue-p tk date)
                   (not (member tk urgent-tasks))
                   (not (my/lifeos-replan--task-advances-outcome-p tk protected-outcome)))
              nil)
             (t (push tk candidate-tasks))))))

      ;; Track skipped work explicitly as deferred
      (dolist (sid skipped-ids)
        (let ((tk (seq-find (lambda (x) (equal (plist-get x :id) sid)) base-tasks))
              (ab (gethash sid prior-accepted-by-source)))
          (push (list :source-id sid
                      :title (or (and tk (plist-get tk :title))
                                 (and ab (my/lifeos-recover-plan-block-title ab))
                                 sid)
                      :reason "Marked skipped in disruption capture")
                deferred)))

      ;; Attempt coordinator/solver-backed recovery first if hook configured
      (let* ((solver-resp
              (when my/lifeos-replan-solver-function
                (condition-case nil
                    (funcall my/lifeos-replan-solver-function scenario)
                  (error nil))))
             (solver-ok (and solver-resp (eq (plist-get solver-resp :status) 'ok)))
             (feasibility-state (cond (solver-ok 'current)
                                      ((and (null candidate-tasks) metadata-broken) 'unavailable)
                                      (t 'local-only)))
             (provenance (cond (solver-ok 'coordinator-solver)
                               ((and (null candidate-tasks) metadata-broken) 'fallback)
                               (t 'local-heuristic)))
             (evidence-note
              (cond
               (solver-ok "Coordinator/solver verified candidate remainder.")
               ((and (null candidate-tasks) metadata-broken)
                "Metadata incomplete; safe flexible regeneration blocked.")
               (t "Local-only deterministic preview; global feasibility is not solver-proved.")))
             (metadata-blocked-p (and (not solver-ok)
                                      (null candidate-tasks)
                                      (not (null metadata-broken))))
             (fallback-action
              (when metadata-blocked-p
                (let ((first-broken (car metadata-broken)))
                  (list :kind 'metadata-repair
                        :source-id (plist-get first-broken :id)
                        :title (plist-get first-broken :title)
                        :message (format "Repair missing duration/readiness on \"%s\" before rebuilding flexible plan."
                                         (plist-get first-broken :title)))))))

        ;; Handle protected outcome (supports multiple candidate tasks advancing it!)
        (when (and protected-outcome (not metadata-blocked-p))
          (let* ((outcome-tasks
                  (seq-filter (lambda (tk)
                                (my/lifeos-replan--task-advances-outcome-p tk protected-outcome))
                              candidate-tasks))
                 (already-kept
                  (seq-some (lambda (kb)
                              (let ((oid (plist-get protected-outcome :id)))
                                (or (and oid (equal (my/lifeos-recover-plan-block-source-id kb) oid))
                                    (and oid (equal (my/lifeos-recover-plan-block-project-id kb) oid)))))
                            kept-blocks)))
            (unless already-kept
              ;; Sort outcome candidates deterministically: shortest/mode-matching/earliest-deadline first
              (let* ((ordered
                      (sort (copy-sequence outcome-tasks)
                            (lambda (a b)
                              (let ((am (if (and pref-mode (equal (plist-get a :work-mode) pref-mode)) 0 1))
                                    (bm (if (and pref-mode (equal (plist-get b :work-mode) pref-mode)) 0 1))
                                    (ad (or (plist-get a :minutes) most-positive-fixnum))
                                    (bd (or (plist-get b :minutes) most-positive-fixnum)))
                                (cond ((/= am bm) (< am bm))
                                      ((/= ad bd) (< ad bd))
                                      (t (string< (or (plist-get a :id) "")
                                                  (or (plist-get b :id) ""))))))))
                     (placed-one nil))
                ;; Preserve sufficient fitting work (at least one fitting task) without fixing all siblings
                (dolist (tk ordered)
                  (unless placed-one
                    (let* ((dur (plist-get tk :minutes))
                           (slot (my/lifeos-replan--find-slot
                                  windows dur (plist-get tk :work-mode) pref-mode)))
                      (when slot
                        (setq placed-one t)
                        (let* ((sid (plist-get tk :id))
                               (s (plist-get slot :start))
                               (e (plist-get slot :end))
                               (prior (gethash sid prior-accepted-by-source))
                               (blk (my/lifeos-recover-make-plan-block
                                     :id (format "replan:%s:%d" sid s)
                                     :kind 'proposed
                                     :authoritative-p nil
                                     :source-id sid
                                     :task-id sid
                                     :project-id (plist-get tk :project-id)
                                     :title (plist-get tk :title)
                                     :start s :end e :minutes dur
                                     :work-mode (plist-get tk :work-mode)
                                     :marker (plist-get tk :marker)
                                     :protected-p t
                                     :rationale "Advances protected outcome")))
                          (push blk placed-blocks)
                          (puthash sid t handled-source-ids)
                          (setq windows (my/lifeos-replan--subtract-interval windows s e))
                          (if (and prior (= s (my/lifeos-recover-plan-block-start prior)))
                              (push (list :source-id sid :title (plist-get tk :title)
                                          :start s :end e :minutes dur
                                          :reason "Protected outcome work stayed in place")
                                    stayed)
                            (push (list :source-id sid :title (plist-get tk :title)
                                        :prior-start (and prior (my/lifeos-recover-plan-block-start prior))
                                        :start s :end e :minutes dur
                                        :reason "Scheduled to advance protected outcome")
                                  moved)))))))
                (unless placed-one
                  (push (format "Protected outcome \"%s\" has no actionable task that fits remaining capacity (%dm left)."
                                (or (plist-get protected-outcome :title)
                                    (plist-get protected-outcome :id))
                                (my/lifeos-replan--total-window-minutes windows))
                        protected-conflicts))))))

        ;; Place remaining candidate tasks (solver-backed or deterministic local-only)
        (unless metadata-blocked-p
          (if solver-ok
              (dolist (p (plist-get solver-resp :placements))
                (let* ((sid (or (plist-get p :source-id) (plist-get p :task-id)))
                       (s (plist-get p :start))
                       (e (plist-get p :end)))
                  (unless (or (gethash sid handled-source-ids) (< s effective-start))
                    (let* ((tk (seq-find (lambda (x) (equal (plist-get x :id) sid)) all-tasks))
                           (prior (gethash sid prior-accepted-by-source))
                           (title (or (plist-get p :title) (and tk (plist-get tk :title)) sid))
                           (blk (my/lifeos-recover-make-plan-block
                                 :id (format "replan-solver:%s:%d" sid s)
                                 :kind 'proposed :authoritative-p nil
                                 :source-id sid :task-id sid
                                 :project-id (and tk (plist-get tk :project-id))
                                 :title title :start s :end e :minutes (- e s)
                                 :work-mode (and tk (plist-get tk :work-mode))
                                 :marker (and tk (plist-get tk :marker))
                                 :rationale "Solver-backed recovery placement")))
                      (push blk placed-blocks)
                      (puthash sid t handled-source-ids)
                      (setq windows (my/lifeos-replan--subtract-interval windows s e))
                      (if (and prior (= s (my/lifeos-recover-plan-block-start prior)))
                          (push (list :source-id sid :title title :start s :end e
                                      :minutes (- e s) :reason "Stayed (solver-backed)")
                                stayed)
                        (push (list :source-id sid :title title
                                    :prior-start (and prior (my/lifeos-recover-plan-block-start prior))
                                    :start s :end e :minutes (- e s)
                                    :reason "Placed/moved (solver-backed)")
                              moved))))))
            ;; Deterministic local-only placement:
            ;; urgent arrivals -> preferred work mode -> earliest deadline -> prior accepted -> priority -> stable ID
            (let* ((remaining-candidates
                    (seq-remove (lambda (tk) (gethash (plist-get tk :id) handled-source-ids))
                                candidate-tasks))
                   (priority-rank '(("A" . 0) ("B" . 1) ("C" . 2) ("D" . 3)))
                   (ordered
                    (sort (copy-sequence remaining-candidates)
                          (lambda (a b)
                            (let* ((au (if (member a urgent-tasks) 0 1))
                                   (bu (if (member b urgent-tasks) 0 1))
                                   (am (if (and pref-mode (equal (plist-get a :work-mode) pref-mode)) 0 1))
                                   (bm (if (and pref-mode (equal (plist-get b :work-mode) pref-mode)) 0 1))
                                   (ad (or (my/lifeos-recover--parse-deadline-minute (plist-get a :deadline))
                                           most-positive-fixnum))
                                   (bd (or (my/lifeos-recover--parse-deadline-minute (plist-get b :deadline))
                                           most-positive-fixnum))
                                   (ap (if (gethash (plist-get a :id) prior-accepted-by-source) 0 1))
                                   (bp (if (gethash (plist-get b :id) prior-accepted-by-source) 0 1))
                                   (ar (alist-get (plist-get a :priority) priority-rank 9 nil #'equal))
                                   (br (alist-get (plist-get b :priority) priority-rank 9 nil #'equal))
                                   (ak (list au am ad ap ar))
                                   (bk (list bu bm bd bp br))
                                   (cmp (cl-loop for x in ak for y in bk
                                                 unless (= x y) return (< x y))))
                              (if (not (null cmp))
                                  cmp
                                (if (equal ak bk)
                                    (string< (or (plist-get a :id) "")
                                             (or (plist-get b :id) ""))
                                  nil)))))))
              (dolist (tk ordered)
                (let* ((sid (plist-get tk :id))
                       (title (plist-get tk :title))
                       (dur (plist-get tk :minutes))
                       (prior (gethash sid prior-accepted-by-source))
                       (d-min (my/lifeos-recover--parse-deadline-minute (plist-get tk :deadline)))
                       ;; If previously accepted block still fits in place and mode compatible, keep it
                       (prior-fits
                        (and prior
                             (>= (my/lifeos-recover-plan-block-start prior) effective-start)
                             (or (null pref-mode) (equal (plist-get tk :work-mode) pref-mode))
                             (seq-some (lambda (w)
                                         (and (<= (plist-get w :start)
                                                  (my/lifeos-recover-plan-block-start prior))
                                              (>= (plist-get w :end)
                                                  (my/lifeos-recover-plan-block-end prior))))
                                       windows)))
                       (slot (if prior-fits
                                 (list :start (my/lifeos-recover-plan-block-start prior)
                                       :end (my/lifeos-recover-plan-block-end prior))
                               (my/lifeos-replan--find-slot
                                windows dur (plist-get tk :work-mode) pref-mode))))
                  (cond
                   ((and slot (or (null d-min) (<= (plist-get slot :end) d-min)))
                    (let* ((s (plist-get slot :start))
                           (e (plist-get slot :end))
                           (blk (my/lifeos-recover-make-plan-block
                                 :id (format "replan-local:%s:%d" sid s)
                                 :kind 'proposed :authoritative-p nil
                                 :source-id sid :task-id sid
                                 :project-id (plist-get tk :project-id)
                                 :title title :start s :end e :minutes dur
                                 :work-mode (plist-get tk :work-mode)
                                 :marker (plist-get tk :marker)
                                 :rationale (if (member tk urgent-tasks)
                                                "Urgent arrival placed locally"
                                              "Local-only recovery placement"))))
                      (push blk placed-blocks)
                      (puthash sid t handled-source-ids)
                      (setq windows (my/lifeos-replan--subtract-interval windows s e))
                      (if (and prior (= s (my/lifeos-recover-plan-block-start prior)))
                          (push (list :source-id sid :title title :start s :end e
                                      :minutes dur :reason "Stayed in existing slot")
                                stayed)
                        (push (list :source-id sid :title title
                                    :prior-start (and prior (my/lifeos-recover-plan-block-start prior))
                                    :start s :end e :minutes dur
                                    :reason (if prior "Moved to fit remaining day"
                                              (if (member tk urgent-tasks)
                                                  "Urgent arrival placed in remaining day"
                                                "Placed in remaining day")))
                              moved))))
                   ;; Previously accepted or urgent or due today -> no longer fits!
                   ((or prior
                        (member tk urgent-tasks)
                        (and d-min (<= d-min (cdr (my/lifeos-recover--day-bounds date)))))
                    (push (list :source-id sid :title title :minutes dur
                                :deadline (plist-get tk :deadline)
                                :reason (format "Needs %dm; cannot fit in remaining capacity (%dm free) %s"
                                                dur (my/lifeos-replan--total-window-minutes windows)
                                                (if (eq provenance 'coordinator-solver)
                                                    "(solver-proved)"
                                                  "(local heuristic assessment)")))
                          no-longer-fits))
                   (t
                    (push (list :source-id sid :title title :minutes dur
                                :deadline (plist-get tk :deadline)
                                :reason "Deferred past today due to remaining capacity")
                          deferred))))))))

        ;; Any remaining unprotected future accepted blocks whose source wasn't in tasks
        (dolist (blk future-accepted)
          (let ((sid (my/lifeos-recover-plan-block-source-id blk)))
            (unless (gethash sid handled-source-ids)
              (let ((dur (my/lifeos-recover-plan-block-minutes blk)))
                (if-let* ((slot (my/lifeos-replan--find-slot windows dur nil pref-mode)))
                    (let ((s (plist-get slot :start))
                          (e (plist-get slot :end)))
                      (push (my/lifeos-recover-make-plan-block
                             :id (format "replan-acc:%s:%d" sid s)
                             :kind 'proposed :authoritative-p nil
                             :source-id sid :task-id (my/lifeos-recover-plan-block-task-id blk)
                             :project-id (my/lifeos-recover-plan-block-project-id blk)
                             :title (my/lifeos-recover-plan-block-title blk)
                             :start s :end e :minutes dur
                             :marker (my/lifeos-recover-plan-block-marker blk)
                             :rationale "Rescheduled accepted block")
                            placed-blocks)
                      (setq windows (my/lifeos-replan--subtract-interval windows s e))
                      (if (= s (my/lifeos-recover-plan-block-start blk))
                          (push (list :source-id sid
                                      :title (my/lifeos-recover-plan-block-title blk)
                                      :start s :end e :minutes dur
                                      :reason "Accepted block stayed in place")
                                stayed)
                        (push (list :source-id sid
                                    :title (my/lifeos-recover-plan-block-title blk)
                                    :prior-start (my/lifeos-recover-plan-block-start blk)
                                    :start s :end e :minutes dur
                                    :reason "Accepted block moved around disruption")
                              moved)))
                  (push (list :source-id sid
                              :title (my/lifeos-recover-plan-block-title blk)
                              :minutes dur
                              :reason "Previously accepted block no longer fits today")
                        no-longer-fits))))))

        ;; Compute material effects: deadline, capacity, intention, protection
        (let* ((stayed (nreverse stayed))
               (moved (nreverse moved))
               (deferred (nreverse deferred))
               (no-longer-fits (nreverse no-longer-fits))
               (remaining-free (my/lifeos-replan--total-window-minutes windows))
               (allocated-mins (- initial-usable remaining-free))
               (deadline-effects
                (delq nil
                      (mapcar (lambda (item)
                                (when-let* ((dl (plist-get item :deadline)))
                                  (format "%s (due %s) does not fit today."
                                          (plist-get item :title)
                                          (my/lifeos-recover--format-deadline-short dl))))
                              (append no-longer-fits deferred))))
               (capacity-effects
                (list :initial-usable-minutes initial-usable
                      :allocated-minutes allocated-mins
                      :unallocated-minutes remaining-free
                      :overrun-minutes overrun
                      :capacity-override remaining-cap))
               (intention-effects
                (delq nil
                      (mapcar (lambda (row)
                                (let ((rem (plist-get row :target-remaining)))
                                  (when (and (numberp rem) (> rem 0))
                                    (format "%s: %dm remaining to weekly target."
                                            (plist-get row :name) rem))))
                              (my/lifeos-recover-snapshot-intentions snapshot))))
               (protection-effects
                (list :protected-blocks-kept (length kept-blocks)
                      :protected-outcome protected-outcome
                      :conflicts (nreverse protected-conflicts)))
               (consequences
                (list :stayed stayed
                      :moved moved
                      :deferred deferred
                      :no-longer-fits no-longer-fits
                      :deadline-effects deadline-effects
                      :capacity-effects capacity-effects
                      :intention-effects intention-effects
                      :protection-effects protection-effects))
               (preview
                (my/lifeos-replan-make-preview
                 :id (format "replan-%s-%d" date now-min)
                 :snapshot snapshot
                 :snapshot-id (my/lifeos-recover-snapshot-id snapshot)
                 :source-fingerprint (my/lifeos-recover-snapshot-source-fingerprint snapshot)
                 :adapter-name (my/lifeos-plan-adapter-name plan-adapter)
                 :horizon-start now-min
                 :effective-start effective-start
                 :date date
                 :disruption disruption
                 :protections protections
                 :scenario scenario
                 :elapsed-history elapsed-history
                 :discarded-proposals discarded-proposals
                 :fixed-blocks future-fixed
                 :kept-blocks (nreverse kept-blocks)
                 :placed-blocks (nreverse placed-blocks)
                 :protected-conflicts (plist-get protection-effects :conflicts)
                 :metadata-blocked-p metadata-blocked-p
                 :fallback-action fallback-action
                 :feasibility-state feasibility-state
                 :provenance provenance
                 :evidence-note evidence-note
                 :consequences consequences
                 :reviewed-p nil
                 :cancelled-p nil
                 :accepted-p nil)))
          (setq my/lifeos-replan--active-preview preview)
          preview)))))

;;; Consequence review & acceptance boundary (Tasks 4.6, 4.7)

(defun my/lifeos-replan-can-accept-p (preview &optional current-fingerprint)
  "Return `(t . nil)' if PREVIEW may be accepted, else `(nil . REASON)'."
  (let* ((snap (my/lifeos-replan-preview-snapshot preview))
         (live-snap my/lifeos-recover--current-snapshot))
    (cond
     ((my/lifeos-replan-preview-cancelled-p preview)
      (cons nil "Recovery preview was cancelled."))
     ((my/lifeos-replan-preview-accepted-p preview)
      (cons nil "Recovery preview was already accepted."))
     ((not (my/lifeos-replan-preview-reviewed-p preview))
      (cons nil "Consequence review must be displayed before acceptance."))
     ((my/lifeos-replan-preview-protected-conflicts preview)
      (cons nil (format "Protected-set conflict prevents acceptance: %s"
                        (string-join (my/lifeos-replan-preview-protected-conflicts preview)
                                     " "))))
     ((my/lifeos-replan-preview-metadata-blocked-p preview)
      (cons nil "Required task metadata is missing; resolve the fallback repair first."))
     ((or (my/lifeos-recover-snapshot-stale-p snap)
          (and live-snap
               (not (equal (my/lifeos-recover-snapshot-source-fingerprint live-snap)
                           (my/lifeos-replan-preview-source-fingerprint preview))))
          (and current-fingerprint
               (not (equal current-fingerprint
                           (my/lifeos-replan-preview-source-fingerprint preview)))))
      (cons nil "Source evidence became stale; refresh and review recovery against current input."))
     (t (cons t nil)))))

(defun my/lifeos-replan-render-review (preview)
  "Render consequence review for PREVIEW in current buffer and mark it reviewed."
  (let* ((inhibit-read-only t)
         (cons-data (my/lifeos-replan-preview-consequences preview))
         (cap (plist-get cons-data :capacity-effects))
         (prot (plist-get cons-data :protection-effects))
         (conflicts (my/lifeos-replan-preview-protected-conflicts preview)))
    (setq-local my/lifeos-replan--buffer-preview preview)
    (setf (my/lifeos-replan-preview-reviewed-p preview) t)
    (erase-buffer)
    (insert (propertize "Replan From Now — Consequence Review\n"
                        'face 'my/lifeos-recover-section))
    (insert (format "Horizon: from %s (effective start %s)  |  Adapter: %s\n"
                    (my/lifeos-recover--format-clock
                     (my/lifeos-replan-preview-horizon-start preview))
                    (my/lifeos-recover--format-clock
                     (my/lifeos-replan-preview-effective-start preview))
                    (my/lifeos-replan-preview-adapter-name preview)))
    (insert (format "Evidence: %s  (%s)\n"
                    (upcase (symbol-name (my/lifeos-replan-preview-feasibility-state preview)))
                    (my/lifeos-replan-preview-evidence-note preview)))
    (insert (format "Capacity: %dm usable  |  %dm planned  |  %dm unallocated%s\n"
                    (or (plist-get cap :initial-usable-minutes) 0)
                    (or (plist-get cap :allocated-minutes) 0)
                    (or (plist-get cap :unallocated-minutes) 0)
                    (if (> (or (plist-get cap :overrun-minutes) 0) 0)
                        (format "  |  %dm overrun" (plist-get cap :overrun-minutes))
                      "")))
    (when (eq (my/lifeos-replan-preview-adapter-name preview) 'builtin)
      (insert (propertize
               "Pre-draft note: Acceptance records ephemeral session focus overrides only (NOT a second accepted Org schedule).\n"
               'face 'my/lifeos-recover-muted)))
    (insert "\n")

    (when conflicts
      (insert (propertize "PROTECTED-SET CONFLICTS (acceptance blocked)\n"
                          'face 'my/lifeos-recover-error))
      (dolist (c conflicts)
        (insert (format "  ! %s\n" c)))
      (insert "\n"))

    (when (my/lifeos-replan-preview-metadata-blocked-p preview)
      (insert (propertize "METADATA BLOCKED (safe regeneration prevented)\n"
                          'face 'my/lifeos-recover-urgent))
      (insert (format "  → %s\n\n"
                      (plist-get (my/lifeos-replan-preview-fallback-action preview) :message))))

    (when-let* ((hist (my/lifeos-replan-preview-elapsed-history preview)))
      (insert (propertize (format "Elapsed history preserved (%d)\n" (length hist))
                          'face 'my/lifeos-recover-muted))
      (dolist (h hist)
        (insert (format "  %s-%s  [%s] %s\n"
                        (my/lifeos-recover--format-clock (plist-get h :start))
                        (my/lifeos-recover--format-clock (plist-get h :end))
                        (plist-get h :status) (plist-get h :title))))
      (insert "\n"))

    (when-let* ((disc (my/lifeos-replan-preview-discarded-proposals preview)))
      (insert (propertize (format "Obsolete future proposals discarded (%d)\n" (length disc))
                          'face 'my/lifeos-recover-muted))
      (dolist (b disc)
        (insert (format "  %s-%s  %s\n"
                        (my/lifeos-recover--format-clock (my/lifeos-recover-plan-block-start b))
                        (my/lifeos-recover--format-clock (my/lifeos-recover-plan-block-end b))
                        (my/lifeos-recover-plan-block-title b))))
      (insert "\n"))

    (dolist (section '((:stayed . "Stayed")
                       (:moved . "Moved / Placed")
                       (:deferred . "Deferred")
                       (:no-longer-fits . "No Longer Fits")))
      (let ((items (plist-get cons-data (car section))))
        (insert (propertize (format "%s (%d)\n" (cdr section) (length items))
                            'face (if (eq (car section) :no-longer-fits)
                                      'my/lifeos-recover-urgent
                                    'my/lifeos-recover-section)))
        (if (null items)
            (insert "  None.\n")
          (dolist (item items)
            (insert (format "  • %s%s — %s\n"
                            (plist-get item :title)
                            (if (plist-get item :start)
                                (format " (%s-%s)"
                                        (my/lifeos-recover--format-clock (plist-get item :start))
                                        (my/lifeos-recover--format-clock (plist-get item :end)))
                              "")
                            (or (plist-get item :reason) "")))))
        (insert "\n")))

    (when-let* ((d-eff (plist-get cons-data :deadline-effects)))
      (insert (propertize "Deadline effects\n" 'face 'my/lifeos-recover-urgent))
      (dolist (e d-eff) (insert (format "  - %s\n" e)))
      (insert "\n"))

    (when-let* ((i-eff (plist-get cons-data :intention-effects)))
      (insert (propertize "Intention effects\n" 'face 'my/lifeos-recover-muted))
      (dolist (e i-eff) (insert (format "  - %s\n" e)))
      (insert "\n"))

    (insert (format "Protection: %d protected block(s) kept%s.\n\n"
                    (or (plist-get prot :protected-blocks-kept) 0)
                    (if-let* ((po (plist-get prot :protected-outcome)))
                        (format "; protected outcome: %s"
                                (or (plist-get po :title) (plist-get po :id)))
                      "")))

    (pcase-let ((`(,ok . ,reason) (my/lifeos-replan-can-accept-p preview)))
      (if ok
          (progn
            (my/lifeos-recover--insert-action-button
             "Accept recovery" #'my/lifeos-replan-accept-command
             "Explicitly accept this reviewed recovery")
            (insert "  "))
        (insert (propertize (format "Acceptance blocked: %s\n" reason)
                            'face 'my/lifeos-recover-error)))
      (my/lifeos-recover--insert-action-button
       "Cancel (leave unchanged)" #'my/lifeos-replan-cancel-command
       "Exit without changing plan or Org state")
      (insert "\n"))
    (goto-char (point-min))))

(defun my/lifeos-replan-show-review (preview)
  "Display consequence review buffer for PREVIEW."
  (let ((buf (get-buffer-create my/lifeos-replan-buffer-name)))
    (with-current-buffer buf
      (my/lifeos-replan-review-mode)
      (my/lifeos-replan-render-review preview))
    (pop-to-buffer buf)
    buf))

(defun my/lifeos-replan-accept (preview &optional allow-risk adapter current-fingerprint)
  "Accept reviewed PREVIEW via active plan adapter after enforcing all guards."
  (pcase-let ((`(,ok . ,reason)
               (my/lifeos-replan-can-accept-p preview current-fingerprint)))
    (unless ok
      (user-error "%s" reason)))
  (let* ((plan-adapter (or adapter (my/lifeos-plan-active-adapter)))
         (snapshot (my/lifeos-replan-preview-snapshot preview))
         (payload (list :preview preview
                        :disruption
                        (let ((d (my/lifeos-replan-preview-disruption preview)))
                          (list :remaining-minutes (my/lifeos-replan-disruption-remaining-minutes d)
                                :work-mode (my/lifeos-replan-disruption-work-mode d)
                                :overrun-minutes (my/lifeos-replan-disruption-overrun-minutes d)))
                        :protections
                        (let ((p (my/lifeos-replan-preview-protections preview)))
                          (list :protected-block-ids (my/lifeos-replan-protections-protected-block-ids p)
                                :protected-outcome (my/lifeos-replan-protections-protected-outcome p)))
                        :consequences (my/lifeos-replan-preview-consequences preview)
                        :placed-blocks (my/lifeos-replan-preview-placed-blocks preview)
                        :kept-blocks (my/lifeos-replan-preview-kept-blocks preview)
                        :discarded-proposals (my/lifeos-replan-preview-discarded-proposals preview)))
         (result (funcall (my/lifeos-plan-adapter-accept-fn plan-adapter)
                          snapshot payload allow-risk)))
    (setf (my/lifeos-replan-preview-accepted-p preview) t)
    (when (eq my/lifeos-replan--active-preview preview)
      (setq my/lifeos-replan--active-preview nil))
    (when (get-buffer my/lifeos-recover-buffer-name)
      (my/lifeos-recover-refresh))
    result))

(defun my/lifeos-replan-cancel (&optional preview)
  "Cancel PREVIEW without modifying plan, ephemeral overrides, or Org state."
  (let ((target (or preview my/lifeos-replan--buffer-preview
                    my/lifeos-replan--active-preview)))
    (when target
      (setf (my/lifeos-replan-preview-cancelled-p target) t)
      (when (eq my/lifeos-replan--active-preview target)
        (setq my/lifeos-replan--active-preview nil)))
    t))

;;; Interactive commands & review mode

(defun my/lifeos-replan-accept-command ()
  "Interactively accept the reviewed recovery preview in current buffer."
  (interactive)
  (let ((preview (or my/lifeos-replan--buffer-preview
                     my/lifeos-replan--active-preview)))
    (unless preview (user-error "No active recovery preview"))
    (let ((res (my/lifeos-replan-accept preview t)))
      (message "%s" (or (plist-get res :message) "Recovery accepted."))
      (when (get-buffer my/lifeos-replan-buffer-name)
        (quit-window t (get-buffer-window my/lifeos-replan-buffer-name))))))

(defun my/lifeos-replan-cancel-command ()
  "Interactively cancel consequence review leaving plan and Org state unchanged."
  (interactive)
  (my/lifeos-replan-cancel)
  (message "Recovery cancelled; plan and Org state unchanged.")
  (quit-window t))

(defun my/lifeos-replan-help ()
  "Show contextual help for `Replan from now' consequence review."
  (interactive)
  (with-help-window "*LifeOS Replan Help*"
    (princ "Replan From Now — Consequence Review\n")
    (princ "====================================\n\n")
    (princ "Preview and cancellation are read-only.\n")
    (princ "  a   my/lifeos-replan-accept-command  Accept reviewed recovery\n")
    (princ "  q/c my/lifeos-replan-cancel-command  Cancel (leave everything unchanged)\n")
    (princ "  h/? my/lifeos-replan-help            This help window\n\n")
    (princ "Without schedule drafts, acceptance stores ephemeral session focus overrides\n")
    (princ "for today only (not a second accepted Org schedule). With schedule drafts,\n")
    (princ "acceptance delegates to the guarded schedule-draft transaction.\n")))

(defvar my/lifeos-replan-review-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "a") #'my/lifeos-replan-accept-command)
    (define-key map (kbd "c") #'my/lifeos-replan-cancel-command)
    (define-key map (kbd "q") #'my/lifeos-replan-cancel-command)
    (define-key map (kbd "h") #'my/lifeos-replan-help)
    (define-key map (kbd "?") #'my/lifeos-replan-help)
    map)
  "Keymap for `my/lifeos-replan-review-mode'.")

(define-derived-mode my/lifeos-replan-review-mode special-mode "LifeOS-Replan"
  "Read-only consequence review mode for `Replan from now'."
  (setq-local truncate-lines nil word-wrap t)
  (visual-line-mode 1))

(defun my/lifeos-replan-from-now (&optional snapshot)
  "Guided on-demand `Replan from now' workflow for the remainder of today."
  (interactive)
  (let* ((snap (or snapshot
                   my/lifeos-recover--buffer-snapshot
                   my/lifeos-recover--current-snapshot
                   (my/lifeos-recover-build-snapshot)))
         (overrun-str (read-string "Overrun minutes (0 for none): " "0"))
         (overrun (max 0 (string-to-number (string-trim overrun-str))))
         (rem-str (read-string "Reduced remaining usable minutes (blank to keep current): "))
         (rem-mins (unless (string-empty-p (string-trim rem-str))
                     (max 0 (string-to-number (string-trim rem-str)))))
         (mode-str (completing-read "Changed work mode (optional): "
                                    (cons "" my/lifeos-work-mode-values) nil t))
         (mode (unless (string-empty-p mode-str) mode-str))
         (urgent-title (string-trim (read-string "Urgent new task title (blank for none): ")))
         (urgent-tasks
          (unless (string-empty-p urgent-title)
            (let ((umins (max 5 (read-number "Urgent task duration (minutes): " 30))))
              (list (list :id (format "urgent:%d" (my/lifeos-recover-snapshot-now-minute snap))
                          :title urgent-title :state "TODO"
                          :eligible t :executable t :minutes umins
                          :work-mode (or mode "Shallow") :priority "A")))))
         (accepted-choices
          (mapcar (lambda (b)
                    (cons (format "%s-%s %s"
                                  (my/lifeos-recover--format-clock
                                   (my/lifeos-recover-plan-block-start b))
                                  (my/lifeos-recover--format-clock
                                   (my/lifeos-recover-plan-block-end b))
                                  (my/lifeos-recover-plan-block-title b))
                          (my/lifeos-recover-plan-block-id b)))
                  (my/lifeos-recover-snapshot-accepted-blocks snap)))
         (protected-ids
          (when accepted-choices
            (let ((sel (completing-read-multiple
                        "Protect accepted blocks (comma-separated, blank for none): "
                        (mapcar #'car accepted-choices) nil t)))
              (delq nil (mapcar (lambda (label) (cdr (assoc label accepted-choices))) sel)))))
         (outcome-names (cons "" (delq nil (mapcar (lambda (tk) (plist-get tk :title))
                                                   (my/lifeos-recover-snapshot-tasks snap)))))
         (outcome-sel (completing-read "Protect one outcome (optional): "
                                       (delete-dups outcome-names) nil nil))
         (protected-outcome
          (unless (string-empty-p (string-trim outcome-sel))
            (let ((m (seq-find (lambda (tk) (equal (plist-get tk :title) outcome-sel))
                               (my/lifeos-recover-snapshot-tasks snap))))
              (list :id (and m (plist-get m :id)) :title outcome-sel))))
         (disruption (my/lifeos-replan-make-disruption
                      :overrun-minutes overrun
                      :remaining-minutes rem-mins
                      :work-mode mode
                      :urgent-tasks urgent-tasks))
         (protections (my/lifeos-replan-make-protections
                       :protected-block-ids protected-ids
                       :protected-outcome protected-outcome))
         (preview (my/lifeos-replan-build-preview snap disruption protections)))
    (my/lifeos-replan-show-review preview)
    preview))

(provide 'lifeos-replan)

;;; lifeos-replan.el ends here
