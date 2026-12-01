;; -*- lexical-binding: t -*-
;;; org/lifeos-vui-hud.el --- Executive-function visual HUD & eas.el chart specs

;;; Commentary:
;; Live-updating visual HUD designed as an executive-function prosthetic:
;; 1. Active Focus & Countdown Strip: emphasized time + elapsed vs. estimate bar
;;    (combats ADHD time blindness).
;; 2. Today Runway Strip: horizontal timeline (`canvas' on Emacs 32 / `svg.el' /
;;    Unicode) showing calendar blocks, prep/leave buffers, accepted schedule
;;    blocks, and a glowing NOW cursor (combats "waiting mode").
;; 3. Emergent Plan Clarity & Solver Feasibility Pulse: updates live the moment
;;    you groom a single field so uncertainty shrinks visually in front of you.
;; 4. Non-Punitive Self-Care Pulse: gentle cues (break/meal/energy/leisure
;;    intentions — never a guilt score).
;; 5. Pure-Elisp Vega-Lite 6 specs (`eas.el`) for interactive Deadline Gantt and
;;    Weekly Intention Balance charts.

;;; Code:

(require 'cl-lib)
(require 'org-clock)
(require 'seq)
(require 'subr-x)
(require 'lifeos-vui-store)

(declare-function eas-render-to-buffer "eas" (spec &optional buffer))
(declare-function my/lifeos-replan-from-now "lifeos-replan" ())
(declare-function my/lifeos-solver-show-portfolio-review "lifeos-solver" ())
(declare-function org-timegrid-week "org-timegrid" ())

(defvar my/lifeos-project-analysis-cache)
(defvar my/lifeos-solver-last-good-result)

;;; Customization (Self-Care & Runway Window)

(defcustom my/lifeos-hud-day-start-hour 8
  "Start hour (0..23) for the Today Runway timeline strip."
  :type 'integer
  :group 'my/lifeos)

(defcustom my/lifeos-hud-day-end-hour 23
  "End hour (1..24) for the Today Runway timeline strip."
  :type 'integer
  :group 'my/lifeos)

(defcustom my/lifeos-hud-break-gentle-minutes 75
  "Minutes of continuous focus before showing a gentle stretch/water cue."
  :type 'integer
  :group 'my/lifeos)

(defvar my/lifeos-hud-self-care-state
  (list :last-break-at nil :last-meal-at nil :energy nil)
  "Ephemeral session self-care cues (non-punitive, never a score).")

;;; Pure Data Computation (Headless-Testable)

(defun my/lifeos-hud-focus-snapshot (&optional now-time)
  "Compute active focus clock snapshot (or idle state) at NOW-TIME."
  (let* ((now (or now-time (current-time)))
         (clocking (and (fboundp 'org-clocking-p) (org-clocking-p))))
    (if (not clocking)
        (list :active nil
              :time-str (format-time-string "%a %b %d · %H:%M" now))
      (let* ((heading (or (and (boundp 'org-clock-heading) org-clock-heading) "Active task"))
             (elapsed (max 0 (or (ignore-errors (org-clock-get-clocked-time)) 0)))
             (est-str (and (boundp 'org-clock-effort) org-clock-effort))
             (est-min (my/lifeos-vui-parse-duration est-str))
             (left-min (and est-min (- est-min elapsed)))
             (ratio (if (and est-min (> est-min 0))
                        (/ (float elapsed) est-min)
                      0.0))
             (tone (cond
                    ((null est-min) 'neutral)
                    ((< left-min 0) 'overrun)
                    ((<= left-min 10) 'approaching)
                    (t 'good))))
        (list :active t
              :time-str (format-time-string "%H:%M" now)
              :heading heading
              :elapsed-minutes elapsed
              :estimate-minutes est-min
              :remaining-minutes left-min
              :ratio ratio
              :tone tone)))))

(defun my/lifeos-hud-clarity-metrics (task-rows project-rows &optional today-str)
  "Compute emergent plan clarity metrics from TASK-ROWS and PROJECT-ROWS.
Returns plist with near-term defined/unknown counts, ratio, and solver summary."
  (let* ((active-tasks (seq-filter
                        (lambda (r)
                          (not (member (upcase (format "%s" (or (plist-get r :todo) "")))
                                       '("DONE" "CANCELLED" "SOMEDAY"))))
                        task-rows))
         (near-tasks (seq-filter
                      (lambda (r)
                        (let ((d (my/lifeos-vui-days-until (plist-get r :deadline) today-str)))
                          (or (null d) (<= d 14))))
                      active-tasks))
         (total-t (length near-tasks))
         (groomed-t (cl-count-if-not (lambda (r) (plist-get r :needs-grooming-p)) near-tasks))
         (active-projs (seq-filter
                        (lambda (r)
                          (not (member (upcase (format "%s" (or (plist-get r :todo) "")))
                                       '("DONE" "CANCELLED" "SOMEDAY"))))
                        project-rows))
         (total-p (length active-projs))
         (groomed-p (cl-count-if-not (lambda (r) (plist-get r :needs-grooming-p)) active-projs))
         (total (+ total-t total-p))
         (groomed (+ groomed-t groomed-p))
         (ratio (if (> total 0) (/ (float groomed) total) 1.0))
         (remaining-min (cl-loop for r in active-tasks
                                 sum (or (my/lifeos-vui-parse-duration (plist-get r :remaining)) 0)))
         (solver-status (cond
                         ((and (boundp 'my/lifeos-solver-last-good-result)
                               my/lifeos-solver-last-good-result)
                          (or (plist-get my/lifeos-solver-last-good-result :portfolioStatus)
                              (plist-get my/lifeos-solver-last-good-result :status)
                              "UNKNOWN"))
                         (t "UNKNOWN"))))
    (list :total-items total
          :groomed-items groomed
          :ungroomed-items (- total groomed)
          :clarity-ratio ratio
          :clarity-pct (round (* 100.0 ratio))
          :active-tasks (length active-tasks)
          :remaining-minutes remaining-min
          :solver-status (format "%s" solver-status))))

(defun my/lifeos-hud-runway-segments (&optional now-time calendar-events plan-blocks)
  "Build normalized Today Runway segments and NOW cursor ratio.
CALENDAR-EVENTS and PLAN-BLOCKS are lists of plists with `:start-min',
`:end-min' (minutes since midnight), `:label', and optional `:prep-min'."
  (let* ((now (or now-time (current-time)))
         (decoded (decode-time now))
         (now-min (+ (* 60 (nth 2 decoded)) (nth 1 decoded)))
         (day-start (* 60 my/lifeos-hud-day-start-hour))
         (day-end (* 60 my/lifeos-hud-day-end-hour))
         (span (float (max 60 (- day-end day-start))))
         (to-ratio (lambda (m) (max 0.0 (min 1.0 (/ (- m day-start) span)))))
         (segments nil)
         (next-hard nil))
    ;; Calendar events + prep/leave buffers
    (dolist (ev calendar-events)
      (let* ((s (plist-get ev :start-min))
             (e (plist-get ev :end-min))
             (prep (or (plist-get ev :prep-min) 0))
             (leave-min (- s prep)))
        (when (> prep 0)
          (push (list :start-ratio (funcall to-ratio leave-min)
                      :end-ratio (funcall to-ratio s)
                      :color "#E5C07B"
                      :char ?▒
                      :label (format "Prep/Leave: %s" (or (plist-get ev :label) "Event")))
                segments))
        (push (list :start-ratio (funcall to-ratio s)
                    :end-ratio (funcall to-ratio e)
                    :color "#C678DD"
                    :char ?█
                    :label (or (plist-get ev :label) "Busy"))
              segments)
        (when (and (> s now-min)
                   (or (null next-hard) (< leave-min (plist-get next-hard :leave-min))))
          (setq next-hard (list :label (or (plist-get ev :label) "Commitment")
                                :start-min s
                                :leave-min leave-min
                                :minutes-until-leave (- leave-min now-min))))))
    ;; Accepted/planned flexible blocks
    (dolist (blk plan-blocks)
      (push (list :start-ratio (funcall to-ratio (plist-get blk :start-min))
                  :end-ratio (funcall to-ratio (plist-get blk :end-min))
                  :color "#61AFEF"
                  :char ?▓
                  :label (or (plist-get blk :label) "Planned"))
            segments))
    (list :now-ratio (funcall to-ratio now-min)
          :now-min now-min
          :segments (nreverse segments)
          :next-hard next-hard)))

(defun my/lifeos-hud-self-care-summary (&optional now-time)
  "Return gentle, non-punitive self-care status text for NOW-TIME."
  (let* ((now (or now-time (current-time)))
         (break-at (plist-get my/lifeos-hud-self-care-state :last-break-at))
         (meal-at (plist-get my/lifeos-hud-self-care-state :last-meal-at))
         (energy (plist-get my/lifeos-hud-self-care-state :energy))
         (cues nil))
    (when energy
      (push (format "Energy: %s" energy) cues))
    (if meal-at
        (let ((hrs (/ (float-time (time-subtract now meal-at)) 3600.0)))
          (push (if (>= hrs 4.0)
                    (format "Last meal %.1fh ago (refuel soon?)" hrs)
                  (format "Meal %.1fh ago" hrs))
                cues))
      (push "Meal: tap to log" cues))
    (when break-at
      (let ((mins (/ (float-time (time-subtract now break-at)) 60.0)))
        (when (>= mins my/lifeos-hud-break-gentle-minutes)
          (push (format "Stretch/water? (%.0fm since break)" mins) cues))))
    (string-join (nreverse cues) " · ")))

(defun my/lifeos-hud-log-meal ()
  "Record a gentle meal check-in timestamp and refresh live HUD."
  (interactive)
  (setq my/lifeos-hud-self-care-state
        (plist-put my/lifeos-hud-self-care-state :last-meal-at (current-time)))
  (run-hooks 'my/lifeos-vui-store-changed-hook)
  (message "Logged meal check-in."))

(defun my/lifeos-hud-log-break ()
  "Record a gentle break/stretch timestamp and refresh live HUD."
  (interactive)
  (setq my/lifeos-hud-self-care-state
        (plist-put my/lifeos-hud-self-care-state :last-break-at (current-time)))
  (run-hooks 'my/lifeos-vui-store-changed-hook)
  (message "Logged break — nice reset."))

(defun my/lifeos-hud-set-energy ()
  "Set an optional non-punitive session energy note (`Low'/`Steady'/`High')."
  (interactive)
  (let ((choice (completing-read "Current energy (for pacing, not a score): "
                                 '("Low (go gentle)" "Steady" "High" "Clear") nil t)))
    (setq my/lifeos-hud-self-care-state
          (plist-put my/lifeos-hud-self-care-state
                     :energy (unless (string-equal choice "Clear") choice)))
    (run-hooks 'my/lifeos-vui-store-changed-hook)))

;;; Vega-Lite 6 Chart Specs for `eas.el'

(defun my/lifeos-hud-gantt-vega-spec (project-rows &optional today-str)
  "Build a Vega-Lite 6 JSON-ready alist for PROJECT-ROWS deadline Gantt (`eas.el')."
  (let* ((today (or today-str (format-time-string "%Y-%m-%d")))
         (values
          (delq nil
                (mapcar (lambda (row)
                          (when-let* ((dl (my/lifeos-vui-normalize-date (plist-get row :deadline))))
                            `((project . ,(or (plist-get row :title) "Untitled"))
                              (start . ,today)
                              (end . ,dl)
                              (status . ,(or (plist-get row :feasibility) "UNKNOWN"))
                              (left_hours . ,(/ (float (or (my/lifeos-vui-parse-duration (plist-get row :left)) 0)) 60.0)))))
                        project-rows))))
    `((description . "LifeOS Project Deadline Runway")
      (width . 520)
      (height . ,(max 120 (* 26 (max 1 (length values)))))
      (data . ((values . ,(vconcat values))))
      (mark . ((type . "bar") (cornerRadius . 3)))
      (encoding
       . ((y . ((field . "project") (type . "nominal") (sort . ((field . "end")))))
          (x . ((field . "start") (type . "temporal") (title . "Runway")))
          (x2 . ((field . "end")))
          (color . ((field . "status") (type . "nominal")))
          (tooltip . [((field . "project") (type . "nominal"))
                      ((field . "end") (type . "temporal"))
                      ((field . "left_hours") (type . "quantitative"))
                      ((field . "status") (type . "nominal"))]))))))

(defun my/lifeos-hud-intentions-vega-spec (intentions)
  "Build a Vega-Lite 6 grouped bar spec comparing target vs. actual+planned hours.
INTENTIONS is a list of plists `(:name STR :target-hours N :actual-hours N :planned-hours N)'."
  (let ((values nil))
    (dolist (it intentions)
      (let ((name (plist-get it :name)))
        (push `((intention . ,name) (kind . "Target") (hours . ,(or (plist-get it :target-hours) 0))) values)
        (push `((intention . ,name) (kind . "Actual") (hours . ,(or (plist-get it :actual-hours) 0))) values)
        (push `((intention . ,name) (kind . "Planned") (hours . ,(or (plist-get it :planned-hours) 0))) values)))
    `((description . "LifeOS Weekly Intention Balance")
      (width . 440)
      (height . 180)
      (data . ((values . ,(vconcat (nreverse values)))))
      (mark . "bar")
      (encoding
       . ((x . ((field . "intention") (type . "nominal")))
          (xOffset . ((field . "kind")))
          (y . ((field . "hours") (type . "quantitative") (title . "Hours")))
          (color . ((field . "kind") (type . "nominal"))))))))

(defun my/lifeos-hud-open-gantt-chart (&optional project-rows)
  "Open the interactive Project Deadline Gantt via `eas.el' (or formatted fallback)."
  (interactive)
  (let* ((rows (or project-rows (my/lifeos-vui-store-rows 'projects)))
         (spec (my/lifeos-hud-gantt-vega-spec rows)))
    (if (require 'eas nil t)
        (eas-render-to-buffer spec "*LifeOS Project Gantt*")
      (with-current-buffer (get-buffer-create "*LifeOS Project Gantt*")
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert "LifeOS Project Deadline Runway (install `eas.el' for Vega-Lite interactive view)\n\n")
          (dolist (row rows)
            (when-let* ((dl (plist-get row :deadline)))
              (let* ((days (or (my/lifeos-vui-days-until dl) 0))
                     (ratio (min 1.0 (max 0.05 (/ (float (max 0 days)) 30.0))))
                     (filled (round (* ratio 16)))
                     (bar (concat "[" (make-string filled ?█) (make-string (max 0 (- 16 filled)) ?░) "]")))
                (insert (format "%-26s  %s (%+3dd)  %s  [%s]\n"
                                (truncate-string-to-width (or (plist-get row :title) "") 26 nil nil "…")
                                dl days bar (or (plist-get row :feasibility) "UNKNOWN"))))))
          (special-mode))
        (pop-to-buffer (current-buffer))))))

(provide 'lifeos-vui-hud)
;;; org/lifeos-vui-hud.el ends here
