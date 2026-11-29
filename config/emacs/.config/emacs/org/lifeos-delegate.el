;; -*- lexical-binding: t -*-
;;; org/lifeos-delegate.el --- Flexible worktree-first agent-shell + diff-review delegation

;;; Commentary:
;; Bridges LifeOS Org tasks and global GitHub Spec Kit features to live
;; `agent-shell' execution inside isolated `space-tree' workspaces paired with
;; live `diff-review' (real major modes, Eglot LSP, PR-style threaded comments).
;;
;; Design goals:
;; - Default to isolated git worktrees (`agent/<slug>'), while exposing EVERY
;;   delegation knob both as `defcustom' and directly inside the `transient'
;;   Delegation Cockpit so defaults stay transparent and easily overridable.
;; - Always perform preflight checks for Org `depends-on' blockers and live
;;   `agent-shell' usage/error/rate-limit states before launch.
;; - Never block when `lifeos-coordinator' is offline: durable `#delegation'
;;   metadata + `[[agent-shell:...]]' + `:DIFF_REVIEW_FILE:' write to Org
;;   immediately, and coordinator invocation registration is async/best-effort.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'transient)
(require 'lifeos-vui-store)
(require 'lifeos-speckit)

(declare-function agent-shell-anthropic-start-claude-code "agent-shell" ())
(declare-function agent-shell-opencode-start-agent "agent-shell" ())
(declare-function agent-shell-antigravity-start-agent "agent-shell" ())
(declare-function agent-shell "agent-shell" ())
(declare-function agent-shell-insert "agent-shell" (&rest args))
(declare-function agent-shell--state "agent-shell" ())
(declare-function agent-shell--usage-has-data-p "agent-shell" (usage))
(declare-function agent-shell--format-usage "agent-shell" (usage))
(declare-function diff-review-find-file "diff-review" (file))
(declare-function diff-review-branch "diff-review" (&optional branch base))
(declare-function my/lifeos-workspace-open-agent "lifeos-workspaces" (slug setup-fn))
(declare-function project-prompt-project-dir "project" ())

;;; Exposed Flexible Defaults (all overridable per-launch in transient cockpit)

(defgroup my/lifeos-delegate nil
  "LifeOS agent delegation defaults and guardrails."
  :group 'my/lifeos
  :prefix "my/lifeos-delegate-")

(defcustom my/lifeos-delegate-use-worktree-default t
  "When non-nil, default to creating an isolated git worktree per delegation."
  :type 'boolean
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-worktree-root nil
  "Optional directory where agent worktrees are placed.
When nil, places worktrees under `<repo-parent>/.worktrees/<repo>-<slug>'."
  :type '(choice (const :tag "Sibling .worktrees/" nil) directory)
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-branch-prefix "agent/"
  "Default git branch prefix for isolated agent worktrees."
  :type 'string
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-base-branch nil
  "Default base branch for worktrees and `diff-review'.
When nil, auto-detects `main', `master', or current `HEAD'."
  :type '(choice (const :tag "Auto-detect" nil) string)
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-default-harness "claude-code"
  "Default agent harness (`claude-code', `opencode', or `antigravity')."
  :type '(choice (const "claude-code") (const "opencode") (const "antigravity"))
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-default-model ""
  "Optional default model override passed to the agent harness (blank = harness default)."
  :type 'string
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-default-permissions "code"
  "Default permission/session profile (`code', `ask-each', `plan-only', `auto-safe')."
  :type '(choice (const "code") (const "ask-each") (const "plan-only") (const "auto-safe"))
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-open-diff-review t
  "When non-nil, open a live `diff-review' buffer alongside `agent-shell'."
  :type 'boolean
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-open-space-tree t
  "When non-nil, open each delegation in its own `space-tree' `work/agent/<slug>' space."
  :type 'boolean
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-coordinator-url "http://127.0.0.1:4317"
  "Optional local `lifeos-coordinator' HTTP base URL for invocation registration."
  :type 'string
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-coordinator-token nil
  "Optional bearer token for `lifeos-coordinator' (falls back to `COORDINATOR_TOKEN' env)."
  :type '(choice (const :tag "From COORDINATOR_TOKEN env" nil) string)
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-coordinator-sync t
  "When non-nil, asynchronously register delegations with `lifeos-coordinator' if reachable."
  :type 'boolean
  :group 'my/lifeos-delegate)

(defcustom my/lifeos-delegate-respect-dependencies t
  "When non-nil, warn and require confirmation before delegating a blocked task."
  :type 'boolean
  :group 'my/lifeos-delegate)

;;; Session State & Registry

(defvar my/lifeos-delegate--sessions (make-hash-table :test #'equal)
  "Registry of delegated agent sessions keyed by slug.")

(defvar my/lifeos-delegate--draft nil
  "Current mutable delegation draft plist displayed/edited in `my/lifeos-delegate-transient'.")

;;; Slug, Git Worktree & `diff-review' Helpers

(defun my/lifeos-delegate-slugify (text)
  "Convert TEXT into a clean git-branch / space-tree slug."
  (let* ((down (downcase (or text "task")))
         (clean (replace-regexp-in-string "[^a-z0-9]+" "-" down))
         (trimmed (string-trim clean "-" "-")))
    (if (string-empty-p trimmed)
        "task"
      (substring trimmed 0 (min (length trimmed) 36)))))

(defun my/lifeos-delegate--git (dir &rest args)
  "Run git ARGS in DIR; return `(EXIT-CODE . STDOUT-STRING)'."
  (let ((default-directory (file-name-as-directory (expand-file-name dir))))
    (with-temp-buffer
      (let ((code (apply #'process-file "git" nil t nil args)))
        (cons code (string-trim (buffer-string)))))))

(defun my/lifeos-delegate-detect-base-branch (repo-dir)
  "Detect base branch in REPO-DIR (`main', `master', or current branch)."
  (or my/lifeos-delegate-base-branch
      (cond
       ((= 0 (car (my/lifeos-delegate--git repo-dir "rev-parse" "--verify" "main"))) "main")
       ((= 0 (car (my/lifeos-delegate--git repo-dir "rev-parse" "--verify" "master"))) "master")
       (t (let ((cur (my/lifeos-delegate--git repo-dir "rev-parse" "--abbrev-ref" "HEAD")))
            (if (and (= 0 (car cur)) (not (string-empty-p (cdr cur))))
                (cdr cur)
              "HEAD"))))))

(defun my/lifeos-delegate-worktree-path (repo-dir slug)
  "Compute target worktree directory path for REPO-DIR and SLUG."
  (let* ((repo-clean (directory-file-name (expand-file-name repo-dir)))
         (repo-name (file-name-nondirectory repo-clean))
         (base-dir (or (and my/lifeos-delegate-worktree-root
                            (expand-file-name my/lifeos-delegate-worktree-root))
                       (expand-file-name ".worktrees" (file-name-directory repo-clean)))))
    (expand-file-name (format "%s-%s" repo-name slug) base-dir)))

(defun my/lifeos-delegate-ensure-worktree (repo-dir branch worktree-dir base-branch)
  "Create isolated git worktree at WORKTREE-DIR on BRANCH from BASE-BRANCH.
Idempotent if WORKTREE-DIR already exists.  Returns WORKTREE-DIR."
  (let ((wt (expand-file-name worktree-dir)))
    (unless (file-directory-p wt)
      (make-directory (file-name-directory wt) t)
      (let* ((branch-exists (= 0 (car (my/lifeos-delegate--git repo-dir "rev-parse" "--verify" branch))))
             (res (if branch-exists
                      (my/lifeos-delegate--git repo-dir "worktree" "add" wt branch)
                    (my/lifeos-delegate--git repo-dir "worktree" "add" "-b" branch wt base-branch))))
        (unless (= 0 (car res))
          (error "git worktree add failed: %s" (cdr res)))))
    wt))

(defun my/lifeos-delegate-ensure-diff-review-file (worktree-dir slug base-branch)
  "Ensure a `diff-review/1' JSON review file exists for WORKTREE-DIR and SLUG.
Returns absolute path to the review file."
  (let* ((common-res (my/lifeos-delegate--git worktree-dir "rev-parse" "--git-common-dir"))
         (git-common (if (= 0 (car common-res))
                         (expand-file-name (cdr common-res) worktree-dir)
                       (expand-file-name ".git" worktree-dir)))
         (review-dir (expand-file-name "diff-review" git-common))
         (review-file (expand-file-name (format "%s.json" slug) review-dir)))
    (unless (file-directory-p review-dir)
      (make-directory review-dir t))
    (unless (file-exists-p review-file)
      (let ((payload `(("format" . "diff-review/1")
                       ("root" . ,(file-name-as-directory (expand-file-name worktree-dir)))
                       ("base" . ,base-branch)
                       ("viewed" . ,(make-hash-table :test #'equal))
                       ("comments" . []))))
        (with-temp-file review-file
          (insert (json-encode payload) "\n"))))
    review-file))

(defun my/lifeos-delegate-read-diff-review-summary (review-file)
  "Parse REVIEW-FILE (`diff-review/1' JSON) into a concise summary plist."
  (if (not (and review-file (file-readable-p review-file)))
      (list :comments 0 :unresolved 0 :verdict nil :label "No review")
    (condition-case nil
        (let* ((json-object-type 'alist)
               (json-array-type 'list)
               (data (json-read-file review-file))
               (comments (alist-get 'comments data))
               (unresolved (cl-count-if-not (lambda (c) (eq (alist-get 'resolved c) t)) comments))
               (verdict (alist-get 'state (alist-get 'verdict data))))
          (list :comments (length comments)
                :unresolved unresolved
                :verdict verdict
                :label (cond
                        (verdict (format "%s (%dc)" (upcase verdict) unresolved))
                        ((> unresolved 0) (format "%d open cmt" unresolved))
                        (t "Review ready"))))
      (error (list :comments 0 :unresolved 0 :verdict nil :label "Review err")))))

;;; Live `agent-shell' Preflight & Telemetry

(defun my/lifeos-delegate-live-agent-buffers ()
  "Return telemetry plists for all live `agent-shell-mode' buffers."
  (let (out)
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (when (derived-mode-p 'agent-shell-mode)
          (let* ((state (and (fboundp 'agent-shell--state)
                             (ignore-errors (agent-shell--state))))
                 (busy (bound-and-true-p shell-maker--busy))
                 (hb (and state (map-nested-elt state '(:heartbeat :status))))
                 (usage (and state (map-elt state :usage)))
                 (usage-str (if (and usage
                                     (fboundp 'agent-shell--usage-has-data-p)
                                     (ignore-errors (agent-shell--usage-has-data-p usage))
                                     (fboundp 'agent-shell--format-usage))
                                (ignore-errors (agent-shell--format-usage usage))
                              ""))
                 (status (cond
                          ((equal hb "error") "ERROR")
                          ((equal hb "awaiting-permission") "NEEDS YOU")
                          (busy "RUNNING")
                          (t "READY"))))
            (push (list :buffer buf
                        :name (buffer-name buf)
                        :dir default-directory
                        :status status
                        :busy busy
                        :usage (or usage-str "")
                        :mode (and state (map-nested-elt state '(:session :mode-id)))
                        :model (and state (map-nested-elt state '(:set-model))))
                  out)))))
    (nreverse out)))

(defun my/lifeos-delegate-preflight (row)
  "Evaluate dependency, usage, and error guardrails before delegating ROW."
  (let* ((blocked (plist-get row :blocked-p))
         (live (my/lifeos-delegate-live-agent-buffers))
         (running (cl-count-if (lambda (s) (equal (plist-get s :status) "RUNNING")) live))
         (needs-you (cl-count-if (lambda (s) (equal (plist-get s :status) "NEEDS YOU")) live))
         (errors (cl-count-if (lambda (s) (equal (plist-get s :status) "ERROR")) live))
         (warnings nil))
    (when blocked
      (push "Task has unmet `depends-on' prerequisites" warnings))
    (when (> errors 0)
      (push (format "%d active agent session(s) in ERROR state" errors) warnings))
    (when (> needs-you 0)
      (push (format "%d active agent session(s) waiting on your permission" needs-you) warnings))
    (list :blocked-p blocked
          :running-count running
          :needs-you-count needs-you
          :error-count errors
          :warnings (nreverse warnings))))

(defun my/lifeos-delegate-hud-summary ()
  "Return a compact status pill string for the Command Center HUD, or nil."
  (let* ((live (my/lifeos-delegate-live-agent-buffers))
         (total (length live))
         (running (cl-count-if (lambda (s) (equal (plist-get s :status) "RUNNING")) live))
         (needs (cl-count-if (lambda (s) (equal (plist-get s :status) "NEEDS YOU")) live)))
    (when (> total 0)
      (format "Agents: %d (%d run%s)"
              total running
              (if (> needs 0) (format " · %d NEEDS YOU" needs) "")))))

;;; Prompt Construction & Coordinator Best-Effort Sync

(defun my/lifeos-delegate-build-prompt (draft)
  "Assemble structured initial prompt from delegation DRAFT plist."
  (let* ((row (plist-get draft :row))
         (spec-stage (plist-get draft :spec-stage))
         (review-file (plist-get draft :review-file))
         (perms (plist-get draft :permissions))
         (title (or (plist-get row :title) (plist-get row :feature) "Delegated task"))
         (lines nil))
    (if (and spec-stage (not (string-empty-p spec-stage)))
        (push (my/lifeos-speckit-build-stage-prompt spec-stage row nil review-file) lines)
      (push (format "Task: %s" title) lines)
      (when-let* ((proj (plist-get row :project)))
        (unless (string-empty-p proj) (push (format "Project: %s" proj) lines)))
      (when-let* ((dl (plist-get row :deadline)))
        (push (format "Deadline: %s" dl) lines))
      (when review-file
        (push (format "Diff review file (read/reply to review comments here): %s" review-file) lines)))
    (push (format "Permission profile: %s" (or perms my/lifeos-delegate-default-permissions)) lines)
    (when (plist-get draft :extra-notes)
      (unless (string-blank-p (plist-get draft :extra-notes))
        (push (format "Additional instructions: %s" (plist-get draft :extra-notes)) lines)))
    (string-join (nreverse lines) "\n")))

(defun my/lifeos-delegate--notify-coordinator-async (draft)
  "Best-effort non-blocking registration with `lifeos-coordinator' HTTP API."
  (when (and my/lifeos-delegate-coordinator-sync
             my/lifeos-delegate-coordinator-url
             (not (string-empty-p my/lifeos-delegate-coordinator-url)))
    (let* ((token (or my/lifeos-delegate-coordinator-token
                      (getenv "COORDINATOR_TOKEN")))
           (row (plist-get draft :row))
           (node-id (or (plist-get row :id) (plist-get draft :slug)))
           (url (concat (string-remove-suffix "/" my/lifeos-delegate-coordinator-url)
                        "/v1/invocations"))
           (payload (json-encode
                     `((registrationKey . ,(format "lifeos-delegate:%s:%s" node-id (plist-get draft :slug)))
                       (verb . "delegate")
                       (sourceNodeId . ,node-id)
                       (harness . ,(plist-get draft :harness))
                       (branch . ,(plist-get draft :branch))
                       (reviewArtifact . ,(plist-get draft :review-file)))))
           (url-request-method "POST")
           (url-request-extra-headers
            (delq nil
                  (list '("Content-Type" . "application/json")
                        (when token (cons "Authorization" (format "Bearer %s" token))))))
           (url-request-data (encode-coding-string payload 'utf-8)))
      (ignore-errors
        (url-retrieve url (lambda (_status)
                            (when (buffer-live-p (current-buffer))
                              (kill-buffer (current-buffer))))
                      nil t t)))))

;;; Execution: Worktree + `space-tree` + `agent-shell` + `diff-review`

(defun my/lifeos-delegate--start-agent-shell (harness workdir prompt)
  "Launch HARNESS `agent-shell' in WORKDIR and seed PROMPT when interactive."
  (let ((default-directory (file-name-as-directory (expand-file-name workdir))))
    (cond
     ((and (string-equal harness "claude-code") (fboundp 'agent-shell-anthropic-start-claude-code))
      (agent-shell-anthropic-start-claude-code))
     ((and (string-equal harness "opencode") (fboundp 'agent-shell-opencode-start-agent))
      (agent-shell-opencode-start-agent))
     ((and (string-equal harness "antigravity") (fboundp 'agent-shell-antigravity-start-agent))
      (agent-shell-antigravity-start-agent))
     ((fboundp 'agent-shell)
      (agent-shell))
     (t
      (let ((buf (get-buffer-create (format "*agent-shell:%s*" (file-name-nondirectory (directory-file-name workdir))))))
        (with-current-buffer buf
          (goto-char (point-max))
          (insert (format "[Harness: %s | Dir: %s]\n%s\n" harness workdir prompt)))
        (switch-to-buffer buf))))
    (let ((shell-buf (current-buffer)))
      (when (and (fboundp 'agent-shell-insert)
                 (derived-mode-p 'agent-shell-mode)
                 prompt (not (string-blank-p prompt)))
        (run-at-time 0.5 nil
                     (lambda (b txt)
                       (when (buffer-live-p b)
                         (with-current-buffer b
                           (ignore-errors (agent-shell-insert :text txt :submit nil)))))
                     shell-buf prompt))
      shell-buf)))

(defun my/lifeos-delegate-launch (&optional draft-override)
  "Execute delegation DRAFT-OVERRIDE (or `my/lifeos-delegate--draft').
Creates worktree, ensures `diff-review' JSON, writes Org `#delegation'
properties, opens `space-tree' `work/agent/<slug>' with `agent-shell' +
`diff-review', and optionally notifies `lifeos-coordinator'."
  (interactive)
  (let* ((draft (or draft-override my/lifeos-delegate--draft))
         (row (plist-get draft :row))
         (preflight (my/lifeos-delegate-preflight row)))
    (unless draft (user-error "No active delegation draft"))
    (when (and my/lifeos-delegate-respect-dependencies
               (plist-get preflight :blocked-p)
               (not (plist-get draft :ignore-deps))
               (not noninteractive)
               (not (yes-or-no-p "Task is blocked by `depends-on' prerequisites. Delegate anyway? ")))
      (user-error "Delegation cancelled due to unmet prerequisites"))
    (let* ((repo (expand-file-name (plist-get draft :repo)))
           (slug (plist-get draft :slug))
           (use-wt (plist-get draft :use-worktree))
           (base (or (plist-get draft :base-branch) (my/lifeos-delegate-detect-base-branch repo)))
           (branch (or (plist-get draft :branch) (concat my/lifeos-delegate-branch-prefix slug)))
           (workdir (if use-wt
                        (my/lifeos-delegate-ensure-worktree
                         repo branch
                         (or (plist-get draft :worktree-dir)
                             (my/lifeos-delegate-worktree-path repo slug))
                         base)
                      repo))
           (review-file (when (plist-get draft :open-diff-review)
                          (my/lifeos-delegate-ensure-diff-review-file workdir slug base)))
           (draft (plist-put (plist-put (plist-put (copy-sequence draft)
                                                   :workdir workdir)
                                        :branch branch)
                             :review-file review-file))
           (prompt (my/lifeos-delegate-build-prompt draft))
           (space-name (format "work/agent/%s" slug))
           (shell-buf nil))
      ;; 1. Write durable metadata back to Org when row is Org-backed
      (when (and (memq (plist-get row :kind) '(task project generic))
                 (or (plist-get row :marker) (plist-get row :file)))
        (ignore-errors
          (my/lifeos-vui-store-set-field row '(:id agent_harness :prop "AGENT_HARNESS") (plist-get draft :harness))
          (my/lifeos-vui-store-set-field row '(:id agent_branch :prop "AGENT_BRANCH") branch)
          (my/lifeos-vui-store-set-field row '(:id agent_worktree :prop "AGENT_WORKTREE") workdir)
          (my/lifeos-vui-store-set-field row '(:id agent_space :prop "AGENT_SPACE") space-name)
          (my/lifeos-vui-store-set-field row '(:id agent_status :prop "AGENT_STATUS") "RUNNING")
          (when review-file
            (my/lifeos-vui-store-set-field row '(:id diff_review_file :prop "DIFF_REVIEW_FILE") review-file))))
      ;; 2. Open dedicated `space-tree' workspace with `agent-shell' + `diff-review'
      (let ((setup-layout
             (lambda ()
               (delete-other-windows)
               (setq shell-buf (my/lifeos-delegate--start-agent-shell
                                (plist-get draft :harness) workdir prompt))
               (when (and review-file (plist-get draft :open-diff-review))
                 (let ((wide (>= (frame-width) 130)))
                   (when wide (select-window (split-window-right)))
                   (if (fboundp 'diff-review-find-file)
                       (diff-review-find-file review-file)
                     (find-file review-file))
                   (when wide (other-window -1)))))))
        (if (and (plist-get draft :open-space-tree)
                 (fboundp 'my/lifeos-workspace-open-agent))
            (my/lifeos-workspace-open-agent slug setup-layout)
          (funcall setup-layout)))
      ;; 3. Record in live session registry & notify coordinator asynchronously
      (puthash slug
               (list :id slug
                     :slug slug
                     :kind 'agent
                     :task (or (plist-get row :title) (plist-get row :feature) slug)
                     :status "RUNNING"
                     :harness (plist-get draft :harness)
                     :model (plist-get draft :model)
                     :permissions (plist-get draft :permissions)
                     :branch branch
                     :workdir workdir
                     :review-file review-file
                     :space space-name
                     :buffer shell-buf
                     :spec-stage (plist-get draft :spec-stage))
               my/lifeos-delegate--sessions)
      (my/lifeos-delegate--notify-coordinator-async draft)
      (run-hooks 'my/lifeos-vui-store-changed-hook)
      (message "Delegated `%s' -> %s (%s)" slug space-name workdir)
      (gethash slug my/lifeos-delegate--sessions))))

;;; Live `[6] Agents` Table Provider

(defun my/lifeos-delegate-rows ()
  "Return hydrated rows for the `[6] Agents' Command Center lens."
  (let ((live-bufs (my/lifeos-delegate-live-agent-buffers))
        (seen-bufs (make-hash-table :test #'eq))
        (rows nil))
    (maphash
     (lambda (_slug entry)
       (let* ((buf (plist-get entry :buffer))
              (live (and buf (seq-find (lambda (b) (eq (plist-get b :buffer) buf)) live-bufs)))
              (rev (my/lifeos-delegate-read-diff-review-summary (plist-get entry :review-file))))
         (when buf (puthash buf t seen-bufs))
         (push (list :id (plist-get entry :slug)
                     :kind 'agent
                     :task (plist-get entry :task)
                     :status (or (and live (plist-get live :status))
                                 (plist-get entry :status)
                                 "IDLE")
                     :harness (or (plist-get entry :harness) "")
                     :branch (or (plist-get entry :branch) "")
                     :usage (or (and live (plist-get live :usage)) "")
                     :diff_summary (plist-get rev :label)
                     :review-file (plist-get entry :review-file)
                     :workdir (plist-get entry :workdir)
                     :workspace (or (plist-get entry :space) "")
                     :buffer buf)
               rows)))
     my/lifeos-delegate--sessions)
    ;; Also surface any unmanaged live `agent-shell' sessions
    (dolist (live live-bufs)
      (let ((buf (plist-get live :buffer)))
        (unless (gethash buf seen-bufs)
          (push (list :id (plist-get live :name)
                      :kind 'agent
                      :task (plist-get live :name)
                      :status (plist-get live :status)
                      :harness (or (plist-get live :model) "agent-shell")
                      :branch ""
                      :usage (or (plist-get live :usage) "")
                      :diff_summary "—"
                      :workdir (plist-get live :dir)
                      :workspace ""
                      :buffer buf)
                rows))))
    (nreverse rows)))

(defun my/lifeos-delegate-open-workspace (agent-row)
  "Jump straight to AGENT-ROW's `space-tree' workspace or `agent-shell' buffer."
  (let ((buf (plist-get agent-row :buffer))
        (space (plist-get agent-row :workspace))
        (rev (plist-get agent-row :review-file)))
    (cond
     ((and space (not (string-empty-p space))
           (fboundp 'my/lifeos-workspace-open-agent)
           (string-prefix-p "work/agent/" space))
      (let ((slug (string-remove-prefix "work/agent/" space)))
        (my/lifeos-workspace-open-agent
         slug
         (lambda ()
           (when (buffer-live-p buf) (switch-to-buffer buf))
           (when (and rev (file-exists-p rev) (>= (frame-width) 130))
             (select-window (split-window-right))
             (if (fboundp 'diff-review-find-file)
                 (diff-review-find-file rev)
               (find-file rev))
             (other-window -1))))))
     ((buffer-live-p buf)
      (pop-to-buffer buf))
     ((and rev (file-exists-p rev))
      (if (fboundp 'diff-review-find-file)
          (diff-review-find-file rev)
        (find-file-other-window rev)))
     (t (user-error "Agent session is no longer live")))))

;;; Flexible `transient` Delegation Cockpit (Exposes All Defaults Clearly!)

(defun my/lifeos-delegate-make-draft (row)
  "Initialize a flexible delegation draft plist from task or Spec Kit ROW."
  (let* ((raw-props (plist-get row :raw-properties))
         (repo (or (plist-get row :repo-root)
                   (my/lifeos-vui--prop raw-props "REPO")
                   (my/lifeos-vui--prop raw-props "DIR")
                   (and (plist-get row :file)
                        (locate-dominating-file (plist-get row :file) ".git"))
                   default-directory))
         (slug (my/lifeos-delegate-slugify (or (plist-get row :feature) (plist-get row :title) "task")))
         (base (my/lifeos-delegate-detect-base-branch repo)))
    (list :row row
          :repo (expand-file-name repo)
          :slug slug
          :use-worktree my/lifeos-delegate-use-worktree-default
          :base-branch base
          :branch (concat my/lifeos-delegate-branch-prefix slug)
          :worktree-dir (my/lifeos-delegate-worktree-path repo slug)
          :harness (or (my/lifeos-vui--prop raw-props "AGENT_HARNESS")
                       my/lifeos-delegate-default-harness)
          :model (or (my/lifeos-vui--prop raw-props "AGENT_MODEL")
                     my/lifeos-delegate-default-model)
          :permissions (or (my/lifeos-vui--prop raw-props "AGENT_PERMISSIONS")
                           my/lifeos-delegate-default-permissions)
          :spec-stage (if (eq (plist-get row :kind) 'spec) "implement" "")
          :open-diff-review my/lifeos-delegate-open-diff-review
          :open-space-tree my/lifeos-delegate-open-space-tree
          :ignore-deps nil
          :extra-notes "")))

(defun my/lifeos-delegate--draft-desc (label key &optional transform)
  "Format transient menu description for LABEL and DRAFT KEY."
  (let* ((val (plist-get my/lifeos-delegate--draft key))
         (shown (if transform (funcall transform val) (format "%s" (or val "")))))
    (format "%-18s %s" label (propertize shown 'face 'transient-value))))

(transient-define-suffix my/lifeos-delegate-set-repo ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Target repo:" :repo #'abbreviate-file-name))
  :transient t
  (interactive)
  (let* ((dir (read-directory-name "Target git repository: " (plist-get my/lifeos-delegate--draft :repo) nil t))
         (slug (plist-get my/lifeos-delegate--draft :slug)))
    (plist-put my/lifeos-delegate--draft :repo (expand-file-name dir))
    (plist-put my/lifeos-delegate--draft :base-branch (my/lifeos-delegate-detect-base-branch dir))
    (plist-put my/lifeos-delegate--draft :worktree-dir (my/lifeos-delegate-worktree-path dir slug))))

(transient-define-suffix my/lifeos-delegate-toggle-worktree ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Isolated worktree:" :use-worktree (lambda (v) (if v "ON (recommended)" "OFF (in-place)"))))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :use-worktree (not (plist-get my/lifeos-delegate--draft :use-worktree))))

(transient-define-suffix my/lifeos-delegate-set-branch ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Branch:" :branch))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :branch
             (read-string "Agent branch name: " (plist-get my/lifeos-delegate--draft :branch))))

(transient-define-suffix my/lifeos-delegate-set-base ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Base branch:" :base-branch))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :base-branch
             (read-string "Base branch: " (plist-get my/lifeos-delegate--draft :base-branch))))

(transient-define-suffix my/lifeos-delegate-set-harness ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Harness:" :harness))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :harness
             (completing-read "Agent harness: " '("claude-code" "opencode" "antigravity") nil t)))

(transient-define-suffix my/lifeos-delegate-set-model ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Model override:" :model (lambda (v) (if (string-empty-p (or v "")) "(harness default)" v))))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :model
             (read-string "Model override (empty = default): " (plist-get my/lifeos-delegate--draft :model))))

(transient-define-suffix my/lifeos-delegate-set-permissions ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Permissions:" :permissions))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :permissions
             (completing-read "Permission profile: " '("code" "ask-each" "plan-only" "auto-safe") nil t)))

(transient-define-suffix my/lifeos-delegate-set-spec-stage ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Spec Kit stage:" :spec-stage (lambda (v) (if (string-empty-p (or v "")) "(none / freeform)" (concat "/speckit." v)))))
  :transient t
  (interactive)
  (let ((pick (completing-read "Spec Kit stage: " (cons "(none)" my/lifeos-speckit-stages) nil t)))
    (plist-put my/lifeos-delegate--draft :spec-stage (if (string-equal pick "(none)") "" pick))))

(transient-define-suffix my/lifeos-delegate-toggle-review ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Open diff-review:" :open-diff-review (lambda (v) (if v "ON (LSP + comments)" "OFF"))))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :open-diff-review (not (plist-get my/lifeos-delegate--draft :open-diff-review))))

(transient-define-suffix my/lifeos-delegate-toggle-space ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Space-tree space:" :open-space-tree (lambda (v) (if v (format "ON (work/agent/%s)" (plist-get my/lifeos-delegate--draft :slug)) "OFF"))))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :open-space-tree (not (plist-get my/lifeos-delegate--draft :open-space-tree))))

(transient-define-suffix my/lifeos-delegate-set-notes ()
  :description (lambda () (my/lifeos-delegate--draft-desc "Extra notes:" :extra-notes (lambda (v) (if (string-empty-p (or v "")) "(none)" v))))
  :transient t
  (interactive)
  (plist-put my/lifeos-delegate--draft :extra-notes
             (read-string "Additional prompt instructions: " (plist-get my/lifeos-delegate--draft :extra-notes))))

(transient-define-prefix my/lifeos-delegate-transient ()
  "Policy-aware LifeOS Agent Delegation & Spec Kit Cockpit."
  [:description
   (lambda ()
     (let* ((row (plist-get my/lifeos-delegate--draft :row))
            (pf (my/lifeos-delegate-preflight row))
            (warns (plist-get pf :warnings)))
       (concat
        (propertize (format "Delegate: %s" (or (plist-get row :title) (plist-get row :feature) "Task"))
                    'face 'bold)
        (format "  [Active agents: %d running · %d needs-you · %d err]"
                (plist-get pf :running-count)
                (plist-get pf :needs-you-count)
                (plist-get pf :error-count))
        (if warns
            (concat "\n" (propertize (concat "⚠ " (string-join warns " | ")) 'face 'warning))
          ""))))
   ["Repository & Worktree Isolation"
    ("r" my/lifeos-delegate-set-repo)
    ("w" my/lifeos-delegate-toggle-worktree)
    ("b" my/lifeos-delegate-set-branch)
    ("B" my/lifeos-delegate-set-base)]
   ["Harness, Permissions & Spec Kit"
    ("h" my/lifeos-delegate-set-harness)
    ("m" my/lifeos-delegate-set-model)
    ("p" my/lifeos-delegate-set-permissions)
    ("k" my/lifeos-delegate-set-spec-stage)
    ("n" my/lifeos-delegate-set-notes)]
   ["Workspace & Launch"
    ("d" my/lifeos-delegate-toggle-review)
    ("s" my/lifeos-delegate-toggle-space)
    ("x" "LAUNCH Agent Workspace" my/lifeos-delegate-launch)
    ("q" "Cancel" transient-quit-one)]])

(defun my/lifeos-delegate-open-cockpit (row)
  "Open the flexible `transient' Delegation Cockpit for ROW."
  (interactive)
  (setq my/lifeos-delegate--draft (my/lifeos-delegate-make-draft row))
  (my/lifeos-delegate-transient))

(provide 'lifeos-delegate)
;;; org/lifeos-delegate.el ends here
