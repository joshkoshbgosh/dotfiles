;; -*- lexical-binding: t -*-
;;; org/org-other-agenda.el --- Primary LifeOS board via org-other-agenda

;;; Commentary:

;; Wires the sibling `org-other-agenda' TextUI board as the primary LifeOS
;; agenda view (`C-c g' / `my/lifeos-agenda'), registering LifeOS section
;; providers (Routines, Next actions, Needs attention, LifeOS status, and
;; grouped Projects) on top of the shared formatting helpers in
;; `lifeos-agenda.el'.
;;
;; Gracefully remains inert if `org-other-agenda' or `textui' is not present on
;; the current machine, letting `my/lifeos-agenda' fall back automatically to
;; the native Org Agenda dashboard.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'lifeos-agenda)

(defcustom my/org-other-agenda-directory
  (expand-file-name
   "org-other-agenda"
   (if (boundp 'my/current-workspace-dir) my/current-workspace-dir "~/Work/"))
  "Directory containing the local `org-other-agenda' checkout."
  :type 'directory
  :group 'my/lifeos)

(defun my/lifeos-other-agenda--ensure-loaded ()
  "Ensure `textui' and `org-other-agenda' are loaded when available.
Returns non-nil when `org-other-agenda' is ready to use."
  (when (file-directory-p my/org-other-agenda-directory)
    (let ((textui-repo (expand-file-name "straight/repos/textui" user-emacs-directory)))
      (when (file-directory-p textui-repo)
        (add-to-list 'load-path textui-repo)))
    (add-to-list 'load-path my/org-other-agenda-directory)
    (and (require 'textui nil t)
         (require 'org-other-agenda nil t))))

(defun my/lifeos-other-agenda--skip-routines ()
  "Skip `routines.org' entries from raw agenda blocks.
Routines are presented in dedicated Morning/Afternoon/Evening LifeOS sections."
  (when (and buffer-file-name
             (string-equal (file-name-nondirectory buffer-file-name) "routines.org"))
    (or (outline-next-heading) (point-max))))

(defun my/lifeos-other-agenda--context (_page)
  "Build one read-only LifeOS snapshot per `org-other-agenda' render frame."
  (my/lifeos-agenda--current-snapshot))

(defun my/lifeos-other-agenda--heading-row (id marker text)
  "Build a heading provider row when MARKER is live, else an info row."
  (if (and (markerp marker) (buffer-live-p (marker-buffer marker)))
      (org-other-agenda-heading-row id marker text)
    (org-other-agenda-info-row id text)))

(defun my/lifeos-other-agenda--routines-provider (period)
  "Return a section provider function for routine day-part PERIOD."
  (lambda (_context)
    (let* ((records (my/lifeos-agenda--routine-records period))
           (section-id (intern (format "lifeos-routine-%s" period)))
           (title (format "%s routine" (capitalize period)))
           (rows
            (cl-loop for record in records
                     for idx from 0
                     collect (my/lifeos-other-agenda--heading-row
                              (format "%s-%d" period idx)
                              (plist-get record :marker)
                              (my/lifeos-agenda--format-routine-row record)))))
      (if rows
          (org-other-agenda-section section-id title :state 'ready :rows rows)
        (org-other-agenda-section section-id title :state 'empty
                                  :message "No remaining routine items.")))))

(defun my/lifeos-other-agenda--ready-provider (context)
  "Return the Next actions provider section for CONTEXT."
  (let* ((snap (plist-get context :data))
         (analysis (plist-get snap :analysis))
         (today (plist-get context :date))
         (sorted (my/lifeos-agenda--ready-records analysis))
         (shown (seq-take sorted my/lifeos-agenda-ready-limit))
         (rows
          (append
           (cl-loop for record in shown
                    for idx from 0
                    collect (my/lifeos-other-agenda--heading-row
                             (or (plist-get record :id) (format "ready-%d" idx))
                             (plist-get record :marker)
                             (my/lifeos-agenda--format-task-row record nil today)))
           (when (> (length sorted) (length shown))
             (list (org-other-agenda-info-row
                    'ready-more
                    (propertize
                     (format "%d more ready tasks hidden."
                             (- (length sorted) (length shown)))
                     'face 'my/lifeos-agenda-muted)))))))
    (if shown
        (org-other-agenda-section 'lifeos-ready "Next actions"
                                  :state 'ready :rows rows)
      (org-other-agenda-section 'lifeos-ready "Next actions"
                                :state 'empty
                                :message "No valid ready tasks."))))

(defun my/lifeos-other-agenda--attention-provider (context)
  "Return the Needs attention provider section for CONTEXT."
  (let* ((snap (plist-get context :data))
         (analysis (plist-get snap :analysis))
         (today (plist-get context :date))
         (records (my/lifeos-agenda--sort-records
                   (my/lifeos-agenda--attention-records analysis)))
         (shown (seq-take records my/lifeos-agenda-attention-limit))
         (hidden (- (length records) (length shown)))
         (rows
          (append
           (cl-loop for record in shown
                    for idx from 0
                    for label = (my/lifeos-agenda--attention-label record analysis)
                    collect (my/lifeos-other-agenda--heading-row
                             (or (plist-get record :id) (format "attn-%d" idx))
                             (plist-get record :marker)
                             (my/lifeos-agenda--format-task-row record label today)))
           (when (> hidden 0)
             (list (org-other-agenda-target-row
                    'attention-more
                    (propertize
                     (format "%d more exceptions hidden — C-. for actions" hidden)
                     'face 'my/lifeos-agenda-muted)
                    'lifeos-status
                    (list :hidden hidden)))))))
    (if shown
        (org-other-agenda-section 'lifeos-attention "Needs attention"
                                  :state 'ready :rows rows)
      (org-other-agenda-section 'lifeos-attention "Needs attention"
                                :state 'empty
                                :message "No task exceptions."))))

(defun my/lifeos-other-agenda--status-provider (context)
  "Return the LifeOS status provider section for CONTEXT."
  (let* ((snap (plist-get context :data))
         (summary (my/lifeos-agenda--status-summary snap))
         (lines (my/lifeos-agenda--format-status-lines summary)))
    (org-other-agenda-section
     'lifeos-status "LifeOS status"
     :state 'ready
     :rows (list (org-other-agenda-target-row
                  'status-primary (car lines) 'lifeos-status summary)
                 (org-other-agenda-target-row
                  'status-details (cdr lines) 'lifeos-status summary)))))

(defun my/lifeos-other-agenda--projects-provider (group-key title)
  "Return a section provider for project group GROUP-KEY with TITLE."
  (lambda (context)
    (let* ((snap (plist-get context :data))
           (today (plist-get context :date))
           (groups (my/lifeos-agenda--grouped-projects snap))
           (items (alist-get group-key groups))
           (section-id (intern (format "lifeos-projects-%s" group-key)))
           (rows
            (cl-loop for item in items
                     for idx from 0
                     for project = (plist-get item :project)
                     collect (my/lifeos-other-agenda--heading-row
                              (or (plist-get project :id)
                                  (format "%s-%d" group-key idx))
                              (plist-get project :marker)
                              (my/lifeos-agenda--format-project-row item today)))))
      (if rows
          (org-other-agenda-section section-id title :state 'ready :rows rows)
        (org-other-agenda-section section-id title :state 'empty
                                  :message "None.")))))

(defun my/lifeos-other-agenda--configure ()
  "Configure `org-other-agenda' with LifeOS sections and defaults."
  (let ((day-providers
         (list (cons 'lifeos-routine-morning
                     (my/lifeos-other-agenda--routines-provider "morning"))
               (cons 'lifeos-routine-afternoon
                     (my/lifeos-other-agenda--routines-provider "afternoon"))
               (cons 'lifeos-routine-evening
                     (my/lifeos-other-agenda--routines-provider "evening"))
               (cons 'lifeos-ready #'my/lifeos-other-agenda--ready-provider)
               (cons 'lifeos-attention #'my/lifeos-other-agenda--attention-provider)
               (cons 'lifeos-status #'my/lifeos-other-agenda--status-provider)
               (cons 'lifeos-projects-attention
                     (my/lifeos-other-agenda--projects-provider
                      'attention "Projects needing attention"))
               (cons 'lifeos-projects-track
                     (my/lifeos-other-agenda--projects-provider
                      'track "Projects on track"))
               (cons 'lifeos-projects-inactive
                     (my/lifeos-other-agenda--projects-provider
                      'inactive "Inactive / uncommitted projects")))))
    (setq org-other-agenda-initial-page 'day
          org-other-agenda-habit-graph t
          org-other-agenda-series
          '((agenda "" ((org-agenda-span 'week)
                        (org-agenda-skip-function
                         #'my/lifeos-other-agenda--skip-routines)))
            (alltodo "" ((org-agenda-skip-function
                          #'my/lifeos-other-agenda--skip-routines))))
          org-other-agenda-provider-context-function
          #'my/lifeos-other-agenda--context
          org-other-agenda-section-providers
          (list (cons 'day day-providers)
                (cons 'agenda day-providers)))))

(defun my/lifeos-other-agenda-open ()
  "Open the LifeOS `org-other-agenda' board."
  (interactive)
  (if (my/lifeos-other-agenda--ensure-loaded)
      (progn
        (my/lifeos-other-agenda--configure)
        (org-other-agenda))
    (my/lifeos-agenda-native)))

;; Configure eagerly when available on disk without opening a buffer at startup.
(when (my/lifeos-other-agenda--ensure-loaded)
  (my/lifeos-other-agenda--configure))

(provide 'org-other-agenda-lifeos)

;;; org-other-agenda.el ends here
