;;; lifeos-vui-store-test.el --- Headless ERT tests for lifeos-vui-store -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(let ((dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path dir t)
  (load (expand-file-name "lifeos-vui-store.el" dir) nil t))

(ert-deftest lifeos-vui-store-duration-and-date-helpers ()
  (should (= 90 (my/lifeos-vui-parse-duration "1:30")))
  (should (= 45 (my/lifeos-vui-parse-duration "45m")))
  (should (= 150 (my/lifeos-vui-parse-duration "2.5h")))
  (should (equal "1:30" (my/lifeos-vui-format-duration 90)))
  (should (equal "2026-11-29" (my/lifeos-vui-normalize-date "<2026-11-29 Sun 14:00>")))
  (should (equal "Today" (my/lifeos-vui-deadline-bucket "2026-11-29" "2026-11-29")))
  (should (equal "Overdue" (my/lifeos-vui-deadline-bucket "2026-11-20" "2026-11-29")))
  (should (equal "Next 7 Days" (my/lifeos-vui-deadline-bucket "2026-12-03" "2026-11-29")))
  (should (equal "No Deadline" (my/lifeos-vui-deadline-bucket nil "2026-11-29"))))

(ert-deftest lifeos-vui-store-auto-discovers-generic-tag-properties ()
  (let* ((rows (list (list :id "sub-1" :title "Spotify"
                           :raw-properties '(:COST "11.99" :RENEWAL "2026-12-01" :ID "sub-1"))
                     (list :id "sub-2" :title "Claude"
                           :raw-properties '(:COST "20" :VENDOR "Anthropic"))))
         (cols (my/lifeos-vui-database-columns '(tag . "subscription") rows))
         (ids (mapcar (lambda (c) (plist-get c :id)) cols)))
    (should (memq 'cost ids))
    (should (memq 'renewal ids))
    (should (memq 'vendor ids))
    (should (eq :number (plist-get (seq-find (lambda (c) (eq (plist-get c :id) 'cost)) cols) :type)))
    (should (eq :date (plist-get (seq-find (lambda (c) (eq (plist-get c :id) 'renewal)) cols) :type)))))

(ert-deftest lifeos-vui-store-filter-sort-and-group-pipeline ()
  (let* ((rows (list
                (list :id "1" :title "Draft essay" :todo "TODO" :priority "B" :project "Philosophy"
                      :deadline "2026-12-02" :remaining 120 :work_mode "Deep" :needs-grooming-p nil)
                (list :id "2" :title "Fix shaders" :todo "NEXT" :priority "A" :project "Game Dev"
                      :deadline "2026-11-30" :remaining 60 :work_mode "Deep" :needs-grooming-p nil)
                (list :id "3" :title "Email prof" :todo "TODO" :priority "A" :project "Ethics"
                      :deadline nil :remaining 15 :work_mode "Shallow" :needs-grooming-p t)
                (list :id "4" :title "Old done" :todo "DONE" :priority "C" :project "Ethics"
                      :deadline "2026-11-10" :remaining 0 :work_mode "Shallow" :needs-grooming-p nil)))
         (cols (my/lifeos-vui-database-columns 'tasks))
         (active (my/lifeos-vui-filter-rows rows '((:col todo :op is-active)) nil "2026-11-29"))
         (sorted (my/lifeos-vui-sort-rows active '((:col deadline :dir :asc) (:col priority :dir :asc)) cols))
         (deep-only (my/lifeos-vui-filter-rows active '((:col work_mode :op eq :val "Deep"))))
         (searched (my/lifeos-vui-filter-rows active nil "shader"))
         (groups (my/lifeos-vui-group-rows sorted 'deadline-bucket "2026-11-29")))
    (should (= 3 (length active)))
    ;; Earliest deadline first, nil deadline always last
    (should (equal '("2" "1" "3") (mapcar (lambda (r) (plist-get r :id)) sorted)))
    (should (= 2 (length deep-only)))
    (should (equal '("2") (mapcar (lambda (r) (plist-get r :id)) searched)))
    ;; Group rollups
    (should (equal '("Next 7 Days" "No Deadline") (mapcar (lambda (g) (plist-get g :key)) groups)))
    (should (= 180 (plist-get (car groups) :remaining-minutes)))
    (should (= 1 (plist-get (cadr groups) :ungroomed-count)))))

(ert-deftest lifeos-vui-store-eld-views-round-trip ()
  (let* ((tmp (make-temp-file "lifeos-views-test-" t))
         (my/lifeos-vui-views-file (expand-file-name "views.eld" tmp)))
    (unwind-protect
        (progn
          (my/lifeos-vui-save-view
           'tasks
           '(:id deep-focus :label "Deep Focus"
             :filters ((:col work_mode :op eq :val "Deep"))
             :sorts ((:col deadline :dir :asc))
             :group-by project))
          (should (file-exists-p my/lifeos-vui-views-file))
          (let* ((views (my/lifeos-vui-views-for-db 'tasks))
                 (custom (seq-find (lambda (v) (eq (plist-get v :id) 'deep-focus)) views)))
            (should custom)
            (should (equal "Deep Focus" (plist-get custom :label)))
            (should (eq 'project (plist-get custom :group-by)))))
      (delete-directory tmp t))))

(ert-deftest lifeos-vui-store-org-write-back-and-quick-dump ()
  (let* ((tmp (make-temp-file "lifeos-org-wb-" t))
         (org-directory tmp)
         (org-todo-keywords '((sequence "TODO" "NEXT" "WAITING" "SOMEDAY" "|" "DONE" "CANCELLED")))
         (inbox (expand-file-name "inbox.org" tmp))
         (my/lifeos-vui-debounce-seconds 0)
         (supertag--initialized nil)
         (notified 0)
         (unsub (my/lifeos-vui-subscribe (lambda () (cl-incf notified)))))
    (unwind-protect
        (progn
          ;; Quick dump with active filter props
          (let ((new-id (my/lifeos-vui-store-quick-dump
                         "Finish philosophy outline"
                         'tasks
                         '(("WORK_MODE" . "Deep") ("EFFORT" . "1:30"))
                         inbox)))
            (should (stringp new-id))
            (should (> notified 0))
            ;; Mutate fields atomically back to Org
            (let ((row (list :id new-id :kind 'task :file inbox :title "Finish philosophy outline")))
              (my/lifeos-vui-store-set-field row '(:id todo) "NEXT")
              (my/lifeos-vui-store-set-field row '(:id deadline :type :date :prop "DEADLINE") "2026-12-04")
              (my/lifeos-vui-store-set-field row '(:id priority) "A")
              (my/lifeos-vui-store-set-field row '(:id effort :type :duration :prop "EFFORT") "2:00"))
            (with-temp-buffer
              (insert-file-contents inbox)
              (let ((txt (buffer-string)))
                (should (string-match-p "\\* NEXT \\[#A\\] Finish philosophy outline #task" txt))
                (should (string-match-p "DEADLINE: <2026-12-04" txt))
                (should (string-match-p ":EFFORT:[ \t]+2:00" txt))
                (should (string-match-p ":WORK_MODE:[ \t]+Deep" txt))))))
      (funcall unsub)
      (when-let* ((b (get-file-buffer inbox))) (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest lifeos-vui-store-hydrates-real-lifeos-planning-record-keys ()
  (let* ((rec (list :id "task-1"
                    :title "Draft essay"
                    :state "TODO"
                    :effort-minutes 120
                    :minutes 90
                    :balance 90
                    :work-mode "Deep"
                    :priority "B"
                    :impact "High"
                    :deadline "<2026-12-03 Thu>"
                    :project-id "proj-1"
                    :project-title "Essay 2"
                    :diagnostics nil
                    :eligible t
                    :tags '("task")))
         (row (my/lifeos-vui--hydrate-task-from-record rec nil)))
    (should (= 120 (plist-get row :effort)))
    (should (= 90 (plist-get row :remaining)))
    (should (equal "Essay 2" (plist-get row :project)))
    (should (equal "READY" (plist-get row :status_badge)))
    (should (null (plist-get row :needs-grooming-p)))))

(provide 'lifeos-vui-store-test)
;;; lifeos-vui-store-test.el ends here
