;; -*- lexical-binding: t -*-
;;; org/lifeos-speckit.el --- Global cross-repo GitHub Spec Kit scanner & launcher

;;; Commentary:
;; Discovers and parses GitHub Spec Kit projects (`.specify/' and `specs/NNN-*/')
;; across all configured workspace roots (e.g. `~/Work/dotfiles',
;; `~/Work/lifeos-coordinator', `~/Work/telos', and any future project repo).
;;
;; Exposes:
;; - `my/lifeos-speckit-rows': VUI table rows for the global `[5] Specs' lens.
;; - `my/lifeos-speckit-feature-progress': concise rollup string for Org
;;   `#project' headings linked via `:SPEC_FEATURE: <repo>:<feature>'.
;; - `my/lifeos-speckit-build-stage-prompt': structured prompts for
;;   `/speckit.specify', `/speckit.clarify', `/speckit.plan', `/speckit.tasks',
;;   `/speckit.analyze', `/speckit.implement', and `/speckit.converge'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defcustom my/lifeos-speckit-roots
  (list (expand-file-name "~/Work"))
  "Root directories scanned (up to depth 2) for GitHub Spec Kit repositories.
Any directory containing `.specify/' or `specs/' is treated as a Spec Kit repo."
  :type '(repeat directory)
  :group 'my/lifeos)

(defconst my/lifeos-speckit-stages
  '("specify" "clarify" "plan" "tasks" "analyze" "implement" "converge")
  "Standard GitHub Spec Kit workflow stages.")

(defvar my/lifeos-speckit--cache nil
  "Cached list of discovered Spec Kit feature plists.")

;;; Discovery & Parsing

(defun my/lifeos-speckit--repo-p (dir)
  "Return non-nil when DIR looks like a GitHub Spec Kit repository root."
  (and (file-directory-p dir)
       (or (file-directory-p (expand-file-name ".specify" dir))
           (file-directory-p (expand-file-name "specs" dir)))))

(defun my/lifeos-speckit-discover-repos (&optional roots)
  "Return sorted list of absolute repo paths containing `.specify/' or `specs/'."
  (let ((search-roots (or roots my/lifeos-speckit-roots))
        (found nil))
    (dolist (root search-roots)
      (let ((expanded (and root (expand-file-name root))))
        (when (and expanded (file-directory-p expanded))
          (when (my/lifeos-speckit--repo-p expanded)
            (cl-pushnew (directory-file-name expanded) found :test #'string-equal))
          (dolist (child (directory-files expanded t "^[^.]"))
            (when (and (file-directory-p child)
                       (not (file-symlink-p child))
                       (my/lifeos-speckit--repo-p child))
              (cl-pushnew (directory-file-name child) found :test #'string-equal))))))
    (sort found #'string<)))

(defun my/lifeos-speckit-parse-tasks-file (file)
  "Parse Markdown checkboxes and phases from GitHub Spec Kit tasks FILE.
Returns plist `(:total N :done D :open O :pct P :next-open STR :items LIST)'."
  (if (not (and file (file-readable-p file)))
      (list :total 0 :done 0 :open 0 :pct 0 :next-open "" :items nil)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (let ((phase "General")
            (items nil)
            (done 0)
            (total 0)
            (next-open nil))
        (while (not (eobp))
          (let ((line (buffer-substring-no-properties (line-beginning-position) (line-end-position))))
            (cond
             ((string-match "^##+[ \t]+\\(.+\\)$" line)
              (setq phase (string-trim (match-string 1 line))))
             ((string-match "^[ \t]*-[ \t]+\\[\\([ xX]\\)\\][ \t]+\\(.+\\)$" line)
              (let* ((checked (not (string-equal (match-string 1 line) " ")))
                     (text (string-trim (match-string 2 line)))
                     (tid (when (string-match "\\`\\([A-Z][0-9]+\\)\\b" text)
                            (match-string 1 text)))
                     (parallel (and (string-match-p "\\[P\\]" text) t)))
                (cl-incf total)
                (if checked
                    (cl-incf done)
                  (unless next-open (setq next-open text)))
                (push (list :id (or tid (format "L%d" (line-number-at-pos)))
                            :done checked
                            :phase phase
                            :parallel parallel
                            :text text
                            :line (line-number-at-pos))
                      items)))))
          (forward-line 1))
        (let ((pct (if (> total 0) (round (* 100.0 (/ (float done) total))) 0)))
          (list :total total
                :done done
                :open (- total done)
                :pct pct
                :next-open (or next-open "")
                :items (nreverse items)))))))

(defun my/lifeos-speckit-infer-stage (feature-dir tasks-summary)
  "Infer current Spec Kit stage label for FEATURE-DIR and TASKS-SUMMARY."
  (let ((has-spec (file-exists-p (expand-file-name "spec.md" feature-dir)))
        (has-plan (file-exists-p (expand-file-name "plan.md" feature-dir)))
        (has-tasks (file-exists-p (expand-file-name "tasks.md" feature-dir)))
        (total (plist-get tasks-summary :total))
        (done (plist-get tasks-summary :done)))
    (cond
     ((and has-tasks (> total 0) (= done total)) "Converged")
     ((and has-tasks (> done 0)) "Implement")
     (has-tasks "Tasks")
     (has-plan "Plan")
     (has-spec "Specify")
     (t "Draft"))))

(defun my/lifeos-speckit-discover-features (&optional roots)
  "Scan ROOTS and return list of Spec Kit feature plists across all repos."
  (let ((repos (my/lifeos-speckit-discover-repos roots))
        (features nil))
    (dolist (repo repos)
      (let* ((repo-name (file-name-nondirectory repo))
             (specs-dir (expand-file-name "specs" repo))
             (constitution (expand-file-name ".specify/memory/constitution.md" repo)))
        (when (file-directory-p specs-dir)
          (dolist (entry (sort (directory-files specs-dir t "^[0-9][0-9][0-9]-") #'string<))
            (when (file-directory-p entry)
              (let* ((feat-name (file-name-nondirectory entry))
                     (tasks-file (expand-file-name "tasks.md" entry))
                     (spec-file (expand-file-name "spec.md" entry))
                     (plan-file (expand-file-name "plan.md" entry))
                     (tsum (my/lifeos-speckit-parse-tasks-file tasks-file))
                     (stage (my/lifeos-speckit-infer-stage entry tsum))
                     (spec-ref (format "%s:%s" repo-name feat-name)))
                (push (list :id spec-ref
                            :kind 'spec
                            :spec-ref spec-ref
                            :repo repo-name
                            :repo-root repo
                            :feature feat-name
                            :feature-dir entry
                            :constitution (when (file-exists-p constitution) constitution)
                            :spec-file (when (file-exists-p spec-file) spec-file)
                            :plan-file (when (file-exists-p plan-file) plan-file)
                            :tasks-file (when (file-exists-p tasks-file) tasks-file)
                            :stage stage
                            :progress (list :done (plist-get tsum :done)
                                            :total (plist-get tsum :total)
                                            :pct (plist-get tsum :pct))
                            :next_task (plist-get tsum :next-open)
                            :tasks-items (plist-get tsum :items)
                            :org_project ""
                            :agent ""
                            :file (or (and (file-exists-p tasks-file) tasks-file)
                                      (and (file-exists-p spec-file) spec-file)
                                      entry))
                      features)))))))
    (setq my/lifeos-speckit--cache (nreverse features))))

(defun my/lifeos-speckit-rows (&optional roots)
  "Return VUI table rows for all discovered GitHub Spec Kit features."
  (my/lifeos-speckit-discover-features roots))

(defun my/lifeos-speckit-feature-progress (spec-ref &optional roots)
  "Return concise progress string (e.g. `14/22 (64%)') for SPEC-REF, or nil."
  (when (and (stringp spec-ref) (not (string-blank-p spec-ref)))
    (let* ((features (or my/lifeos-speckit--cache
                         (my/lifeos-speckit-discover-features roots)))
           (match (seq-find (lambda (f)
                              (or (string-equal (plist-get f :spec-ref) spec-ref)
                                  (string-equal (plist-get f :feature) spec-ref)))
                            features)))
      (when match
        (let* ((p (plist-get match :progress))
               (done (plist-get p :done))
               (total (plist-get p :total))
               (pct (plist-get p :pct)))
          (if (> total 0)
              (format "%d/%d (%d%%)" done total pct)
            (plist-get match :stage)))))))

;;; Interactive Navigation & Stage Prompts

(defun my/lifeos-speckit-open-doc (row &optional which)
  "Open `spec.md', `plan.md', or `tasks.md' for Spec Kit feature ROW."
  (let* ((key (pcase (or which 'tasks)
                ('spec :spec-file)
                ('plan :plan-file)
                (_ :tasks-file)))
         (path (or (plist-get row key)
                   (plist-get row :spec-file)
                   (plist-get row :feature-dir))))
    (unless (and path (file-exists-p path))
      (user-error "No Spec Kit file found for %s" (plist-get row :spec-ref)))
    (find-file-other-window path)))

(defun my/lifeos-speckit-build-stage-prompt (stage feature-row &optional slice-text review-file)
  "Build an actionable prompt to run `/speckit.STAGE' on FEATURE-ROW.
Includes `SPECIFY_FEATURE_DIRECTORY', `.specify/memory/constitution.md',
optional SLICE-TEXT, and optional `diff-review' JSON path REVIEW-FILE."
  (let* ((feat-dir (plist-get feature-row :feature-dir))
         (const-file (plist-get feature-row :constitution))
         (next-t (or slice-text (plist-get feature-row :next_task)))
         (parts (list (format "/speckit.%s" stage))))
    (when feat-dir
      (push (format "Feature directory: %s (set SPECIFY_FEATURE_DIRECTORY=%s)" feat-dir feat-dir) parts))
    (when const-file
      (push (format "Respect repository constitution: %s" const-file) parts))
    (when (and next-t (not (string-blank-p next-t)))
      (push (format "Focus slice / next task: %s" next-t) parts))
    (when review-file
      (push (format "Diff review file (read/reply to review comments here): %s" review-file) parts))
    (string-join (nreverse parts) "\n")))

(provide 'lifeos-speckit)
;;; org/lifeos-speckit.el ends here
