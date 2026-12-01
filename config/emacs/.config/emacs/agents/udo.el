;; -*- lexical-binding: t -*-
;;; agents/udo.el --- `udo' (Un-interactively DO things) — ambient agent delegation

;;; Commentary:
;; A playful counterpoint to Emacs's `ido' (Interactively DO things):
;;
;; - `udo' (`C-c X`): 1-line minibuffer prompt → quietly delegates in the
;;   background via `agent-shell--start' (:no-focus t, :new-session t,
;;   :session-strategy 'new) with ZERO splits, ZERO popups, and reviewable
;;   history in `review-workbench'.
;; - `udo-later' (`C-c F`): park & forget for autonomous overnight handling
;;   (attention-aware; never interrupts while clocked in).
;; - `udo-curtain' (`C-u C-c X`): peek behind the curtain (`*udo*' via
;;   `@effect/ui-emacs') to see active/recent runs, open diffs in
;;   `review-workbench', review `udo-later' & digest items, or pull opt-in
;;   `agent-shell' levers (collapsed by default).

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)

(defgroup udo nil
  "Un-interactively DO things: ambient background delegation for Emacs."
  :group 'convenience
  :prefix "udo-")

(defcustom udo-state-dir
  (expand-file-name
   "lifeos"
   (or (getenv "XDG_STATE_HOME")
       (expand-file-name "~/.local/state")))
  "Directory storing `udo-config.json', `udo-runs.json', `friction-queue.jsonl', and `morning-digest.json'."
  :type 'directory
  :group 'udo)

(defcustom udo-package-root
  (expand-file-name "~/Work/lifeos-ui")
  "Path to the standalone `lifeos-ui' `@effect/ui-emacs' package containing `src/UdoDaemon.ts'."
  :type 'directory
  :group 'udo)

;; Backwards-compatible variable aliases for existing tests and helpers
;; (only define when not already bound as independent vars to avoid warnings).
(unless (and (boundp 'my/friction-state-dir)
             (not (eq (indirect-variable 'my/friction-state-dir) 'udo-state-dir)))
  (defvaralias 'my/friction-state-dir 'udo-state-dir))
(unless (and (boundp 'my/friction-package-root)
             (not (eq (indirect-variable 'my/friction-package-root) 'udo-package-root)))
  (defvaralias 'my/friction-package-root 'udo-package-root))

(defvar udo--connection nil
  "Active `effect-ui-connection' for `*udo*'.")

(defvar udo--captured-context nil
  "Most recent Emacs buffer context captured before opening `*udo*'.")

(defvar udo-mode-line-status ""
  "Subtle clickable mode-line indicator shown while a background `udo' run is active.")

(put 'udo-mode-line-status 'risky-local-variable t)

(unless (memq 'udo-mode-line-status global-mode-string)
  (setq global-mode-string (append global-mode-string '(udo-mode-line-status))))

(defvar udo--pending-approval-buffer nil
  "When non-nil, buffer name of a background `udo' agent awaiting user approval.")

(defun udo--mode-line-click ()
  "Jump directly to a pending permission buffer if one exists, else open `*udo*' curtain."
  (interactive)
  (if (and udo--pending-approval-buffer (get-buffer udo--pending-approval-buffer))
      (pop-to-buffer udo--pending-approval-buffer)
    (udo-curtain)))

(defun udo--set-mode-line (label &optional face)
  "Update subtle clickable mode-line indicator to LABEL (or empty string)."
  (setq udo-mode-line-status
        (if (or (null label) (string-empty-p label))
            ""
          (propertize (format " %s " label)
                      'face (or face 'mode-line-emphasis)
                      'help-echo "mouse-1: Peek behind the udo curtain (or jump to pending approval)"
                      'local-map (let ((m (make-sparse-keymap)))
                                   (define-key m [mode-line mouse-1] #'udo--mode-line-click)
                                   m))))
  (force-mode-line-update t))

;; -----------------------------------------------------------------------------
;; Durable State Helpers (`udo-later' queue & attention-aware digest)
;; -----------------------------------------------------------------------------

(defun udo-queue-file ()
  "Return path to the append-only `udo-later' JSONL queue file."
  (expand-file-name "friction-queue.jsonl" udo-state-dir))

(defun udo-digest-file ()
  "Return path to the autonomous digest JSON file."
  (expand-file-name "morning-digest.json" udo-state-dir))

(defun udo-attention-available-p ()
  "Return non-nil when the user is not actively clocked into a focus block."
  (not (and (fboundp 'org-clocking-p) (org-clocking-p))))

(defun udo--relevant-minor-modes ()
  "Return a short vector of active UX-relevant minor modes in `current-buffer'."
  (let ((interesting '(corfu-mode eglot--managed-mode org-mode
                       effect-ui-mode vertico-mode infocast-global-mode
                       diff-review-mode flymake-mode))
        (active nil))
    (dolist (m interesting)
      (when (and (boundp m) (symbol-value m))
        (push (symbol-name m) active)))
    (vconcat (nreverse active))))

(defun udo--append-jsonl (record)
  "Atomically append JSON-encoded RECORD to the `udo-later' queue."
  (let ((file (udo-queue-file)))
    (make-directory (file-name-directory file) t)
    (let ((line (concat (json-serialize record) "\n")))
      (write-region line nil file 'append 'silent))
    file))

(defun udo--git-cmd (dir &rest args)
  "Run git ARGS in DIR and return trimmed stdout, or nil on error."
  (when (and dir (file-directory-p dir) (executable-find "git"))
    (let ((default-directory dir))
      (with-temp-buffer
        (when (zerop (apply #'process-file "git" nil t nil args))
          (let ((out (string-trim (buffer-string))))
            (unless (string-empty-p out) out)))))))

(defun udo--git-root ()
  "Return git top-level directory for a file-backed buffer, or nil.
For virtual dashboard buffers (like `*LifeOS Home*'), returns nil so background
agents default to `~/Work' instead of arbitrarily anchoring on `dotfiles'."
  (when-let* ((dir (and buffer-file-name (file-name-directory buffer-file-name))))
    (udo--git-cmd dir "rev-parse" "--show-toplevel")))

;;;###autoload
(defun udo-later (task &optional category)
  "Queue TASK out of sight for autonomous later handling without breaking flow.
Optional CATEGORY defaults to \"udo\"."
  (interactive
   (list (udo--read-input "udo later: ")))
  (udo--dispatch task t category))

(defun udo--queue-request (task category ctx metadata)
  (when (string-blank-p task)
    (user-error "Empty udo-later note ignored"))
  (let* ((cat (or category "udo"))
         (id (format "udo-%s-%04x"
                     (format-time-string "%Y%m%d-%H%M%S")
                     (random 65536)))
         (repo-root (alist-get 'repoRoot ctx))
         (record
          `((id . ,id)
            (createdAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
            (category . ,cat)
            (status . "pending")
            (note . ,(string-trim task))
            (majorMode . ,(symbol-name major-mode))
            (bufferName . ,(buffer-name))
            (fileName . ,(or (and buffer-file-name
                                  (file-name-nondirectory buffer-file-name))
                             :null))
            (repoRoot . ,repo-root)
            (baseRev . ,(alist-get 'baseRev ctx))
            (request . ,metadata)
            (lastCommand . ,(if last-command (symbol-name last-command) :null))
            (minorModes . ,(udo--relevant-minor-modes)))))
    (udo--append-jsonl record)
    (message "Queued for udo-later (%s) — out of sight, back to flow." id)
    record))

(defun udo-read-queue ()
  "Read all entries from the `udo-later' queue as a list of alists."
  (let ((file (udo-queue-file))
        (entries nil))
    (when (file-exists-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (while (not (eobp))
          (let ((line (string-trim (buffer-substring-no-properties
                                    (line-beginning-position)
                                    (line-end-position)))))
            (unless (string-empty-p line)
              (when-let* ((parsed (ignore-errors
                                    (json-parse-string line :object-type 'alist))))
                (push parsed entries))))
          (forward-line 1))))
    (nreverse entries)))

(defun udo-read-digest ()
  "Read autonomous digest items from `morning-digest.json' as a list of alists."
  (let ((file (udo-digest-file)))
    (if (not (file-exists-p file))
        nil
      (let ((parsed (ignore-errors
                      (with-temp-buffer
                        (insert-file-contents file)
                        (json-parse-buffer :object-type 'alist :array-type 'list)))))
        (cond
         ((and (listp parsed) (alist-get 'items parsed))
          (alist-get 'items parsed))
         ((listp parsed) parsed)
         (t nil))))))

(defun udo--write-digest (items)
  "Atomically write digest ITEMS list to `morning-digest.json'."
  (let* ((file (udo-digest-file))
         (tmp (concat file ".tmp")))
    (make-directory (file-name-directory file) t)
    (with-temp-file tmp
      (insert (json-encode `((format . "lifeos-morning-digest/1")
                             (updatedAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
                             (items . ,(vconcat items))))
              "\n"))
    (rename-file tmp file t)))

(defun udo-unread-digest-items ()
  "Return list of unacknowledged items in `morning-digest.json'."
  (cl-remove-if (lambda (it) (eq (alist-get 'acknowledged it) t))
                (udo-read-digest)))

(defun udo-digest-summary ()
  "Return concise status string for unread digest & pending `udo-later' queue, or nil."
  (let* ((unread (udo-unread-digest-items))
         (pending (cl-count-if (lambda (e) (equal (alist-get 'status e) "pending"))
                               (udo-read-queue)))
         (parts nil))
    (when (> (length unread) 0)
      (let ((fixes (cl-count-if (lambda (i) (equal (alist-get 'kind i) "fixed")) unread))
            (tips (cl-count-if (lambda (i) (equal (alist-get 'kind i) "existing_tool")) unread))
            (qs (cl-count-if (lambda (i) (equal (alist-get 'kind i) "needs_followup")) unread)))
        (when (> fixes 0) (push (format "%d fixed" fixes) parts))
        (when (> tips 0) (push (format "%d tip%s" tips (if (= tips 1) "" "s")) parts))
        (when (> qs 0) (push (format "%d question%s" qs (if (= qs 1) "" "s")) parts))
        (unless parts (push (format "%d digest item%s" (length unread)
                                    (if (= (length unread) 1) "" "s")) parts))))
    (when (> pending 0)
      (push (format "%d parked for tonight" pending) parts))
    (when parts
      (string-join (nreverse parts) " · "))))

(defun udo-acknowledge-item (id)
  "Mark digest item ID as acknowledged."
  (let ((items (mapcar (lambda (it)
                         (if (equal (alist-get 'id it) id)
                             (append (assq-delete-all 'acknowledged (copy-alist it))
                                     '((acknowledged . t)))
                           it))
                       (udo-read-digest))))
    (udo--write-digest items)))

(defun udo-answer-followup (id answer)
  "Record async ANSWER for digest item ID and queue it for the next autonomous run."
  (udo--append-jsonl
   `((id . ,(format "reply-%s-%04x" (format-time-string "%Y%m%d-%H%M%S") (random 65536)))
     (inReplyTo . ,id)
     (createdAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
     (category . "followup_reply")
     (status . "pending")
     (note . ,(string-trim answer))))
  (udo-acknowledge-item id)
  (message "Queued your reply for the next autonomous run."))

;; -----------------------------------------------------------------------------
;; Silent Background Execution & `@effect/ui-emacs' `*udo*' Curtain Host Adapter
;; -----------------------------------------------------------------------------

(defun udo--resolve-node ()
  "Find `node' executable, checking `exec-path' and NVM installs."
  (or (executable-find "node")
      (car (last (sort (file-expand-wildcards
                        (expand-file-name "~/.config/nvm/versions/node/*/bin/node"))
                       #'string<)))
      "node"))

(defun udo--messages-tail (&optional lines)
  "Return last LINES of `*Messages*' as a plain string."
  (let ((n (or lines 30)))
    (if-let* ((buf (get-buffer "*Messages*")))
        (with-current-buffer buf
          (save-excursion
            (goto-char (point-max))
            (forward-line (- n))
            (buffer-substring-no-properties (point) (point-max))))
      "")))

(defun udo--parser (request)
  "Send JSON on stdin, never via shell interpolation or process arguments."
  (let ((bin (expand-file-name "dist/UdoParserBin.js" udo-package-root))
        (default-directory udo-package-root)
        (coding-system-for-read 'utf-8-unix) (coding-system-for-write 'utf-8-unix))
    (unless (file-readable-p bin) (user-error "Build lifeos-ui with pnpm build first"))
    (with-temp-buffer
      (insert (json-serialize request))
      (unless (equal 0 (call-process-region (point-min) (point-max) (udo--resolve-node)
                                            t '(t t) nil bin))
        (user-error "udo: %s" (string-trim (buffer-string))))
      (goto-char (point-min))
      (json-parse-buffer :object-type 'alist :null-object :null :false-object :false))))

(defun udo--inventory (&optional target)
  (let* ((work (expand-file-name "~/Work/"))
         (repos (seq-filter (lambda (n) (and (file-directory-p (expand-file-name n work))
                                             (file-exists-p (expand-file-name (concat n "/.git") work))))
                            (directory-files work nil directory-files-no-dot-files-regexp)))
         (skills (make-hash-table :test #'equal))
         (root (or target (udo--git-root) work)))
    (dolist (dir (list (expand-file-name "~/.agents/skills") (expand-file-name ".agents/skills" root)))
      (dolist (file (file-expand-wildcards (expand-file-name "*/SKILL.md" dir)))
        (puthash (file-name-nondirectory (directory-file-name (file-name-directory file))) file skills)))
    `((repos . ,(vconcat repos)) (skills . ,skills) (region . ,(if (use-region-p) t :false))
      (buffers . ,(vconcat (seq-remove (lambda (n) (string-prefix-p " " n))
                                       (mapcar #'buffer-name (buffer-list))))))))

(defvar-local udo--catalog nil)
(defvar-local udo--prompt-inventory nil)
(defun udo--minibuffer-capf ()
  (let ((end (point)))
    (save-excursion
      (skip-chars-backward "^ \t\n" (minibuffer-prompt-end))
      (when (and (< (point) end) (memq (char-after) '(?# ?@ ?/)))
        (unless udo--catalog
          (setq udo--catalog (append (udo--parser `((op . "catalog") (inventory . ,udo--prompt-inventory))) nil)))
        (list (point) end (mapcar (lambda (x) (aref x 0)) udo--catalog)
              :annotation-function (lambda (s)
                                     (when-let* ((x (seq-find (lambda (row) (equal s (aref row 0))) udo--catalog)))
                                       (concat "  " (aref x 1))))
              :exclusive 'no)))))

(defun udo--read-input (prompt)
  (let ((inv (udo--inventory)))
    (minibuffer-with-setup-hook
        (lambda ()
          (setq-local udo--prompt-inventory inv
                      completion-at-point-functions '(udo--minibuffer-capf))
          (when (fboundp 'corfu-mode)
            (setq-local corfu-auto-prefix 1)
            (corfu-mode 1))
          (use-local-map (copy-keymap (current-local-map)))
          (local-set-key (kbd "TAB") #'completion-at-point))
      (read-string prompt))))

(defun udo--capture-point-context ()
  "Describe the source position without evaluating buffer content."
  (let ((common `((filePath . ,(or buffer-file-name :null)) (lineNumber . ,(line-number-at-pos)))))
    (append common
            (cond
             ((derived-mode-p 'org-mode)
              (unless (org-before-first-heading-p)
                `((heading . ,(org-get-heading t t t t))
                  (outline . ,(vconcat (org-get-outline-path)))
                  (properties . ,(mapcar (lambda (k) (cons (intern k) (or (org-entry-get nil k) :null)))
                                         '("ID" "EFFORT" "DEADLINE" "SCHEDULED"))))))
             ((derived-mode-p 'effect-ui-mode)
              (let* ((id (get-text-property (point) 'effect-ui-node-id))
                     (node (and id (bound-and-true-p effect-ui-dom--mount)
                                (effect-ui-dom--node effect-ui-dom--mount id))))
                `((nodeId . ,(or id :null)) (tag . ,(if node (symbol-name (effect-ui-node-tag node)) :null))
                  (text . ,(if node (buffer-substring-no-properties
                                     (effect-ui-node-start node)
                                     (min (+ 500 (effect-ui-node-start node)) (effect-ui-node-content-end node))) ""))
                  (face . ,(format "%S" (get-char-property (point) 'face)))
                  (overlays . ,(vconcat (mapcar (lambda (o) (format "%s..%s face=%S" (overlay-start o)
                                                                     (overlay-end o) (overlay-get o 'face)))
                                                (overlays-at (point))))))))
             ((derived-mode-p 'prog-mode)
              `((defun . ,(or (and (require 'which-func nil t) (which-function)) :null))
                (diagnostics . ,(vconcat
                                 (when (bound-and-true-p flymake-mode)
                                   (mapcar #'flymake-diagnostic-text
                                           (flymake-diagnostics (line-beginning-position) (line-end-position))))))))))))

(defun udo--attachments (mentions include-point)
  (let ((rows (when include-point
                (list `((name . "point") (text . ,(json-serialize (udo--capture-point-context))))))))
    (seq-doseq (name mentions)
      (let ((text (pcase name
                    ("here" (buffer-substring-no-properties (max (point-min) (- (point) 600))
                                                            (min (point-max) (+ (point) 600))))
                    ("messages" (udo--messages-tail))
                    ("region" (unless (use-region-p) (user-error "No active region"))
                     (buffer-substring-no-properties (region-beginning) (min (region-end) (+ 2400 (region-beginning)))))
                    (_ (with-current-buffer (or (get-buffer (substring name 4)) (user-error "Buffer closed"))
                         (buffer-substring-no-properties (point-min) (min (point-max) (+ 2400 (point-min)))))))))
        (push `((name . ,name) (text . ,(substring text 0 (min 2400 (length text))))) rows)))
    (vconcat (nreverse rows))))

(defun udo--theme-summary ()
  "Return a compact string summarizing active theme and key UI face fg/bg colors."
  (let ((themes (if custom-enabled-themes
                    (mapconcat #'symbol-name custom-enabled-themes ", ")
                  "default"))
        (faces
         (mapconcat
          #'identity
          (delq nil
                (mapcar
                 (lambda (f)
                   (when (facep f)
                     (format "%s(fg=%s bg=%s)"
                             f
                             (face-attribute f :foreground nil t)
                             (face-attribute f :background nil t))))
                 '(default shadow widget-field highlight warning success error)))
          " ")))
    (format "themes=[%s] %s" themes faces)))

(defun udo--buffer-snippet ()
  "Return compact visible text + non-hl-line overlays for UI/special buffers."
  (when (or (derived-mode-p 'effect-ui-mode) (derived-mode-p 'special-mode))
    (let* ((text (save-restriction
                   (widen)
                   (buffer-substring-no-properties
                    (point-min) (min (point-max) 1100))))
           (ovs (delq nil
                      (mapcar (lambda (o)
                                (let ((bs (overlay-get o 'before-string))
                                      (as (overlay-get o 'after-string))
                                      (fc (overlay-get o 'face)))
                                  (unless (eq fc 'hl-line)
                                    (cond
                                     (bs (format "overlay@%d before-string=%S face=%S"
                                                 (overlay-start o)
                                                 (substring-no-properties bs)
                                                 (get-text-property 0 'face bs)))
                                     (as (format "overlay@%d after-string=%S"
                                                 (overlay-start o)
                                                 (substring-no-properties as)))
                                     (fc (format "overlay@%d..%d face=%S"
                                                 (overlay-start o) (overlay-end o) fc))))))
                              (overlays-in (point-min) (point-max))))))
      (if ovs
          (concat text "\n[Overlays]\n" (string-join ovs "\n"))
        text))))

(defun udo--capture-live-context (&optional initial-task)
  "Capture a native-JSON-safe alist of live context from the current buffer."
  (let* ((repo-root (udo--git-root))
         (git-branch (and repo-root (udo--git-cmd repo-root "rev-parse" "--abbrev-ref" "HEAD")))
         (base-rev (and repo-root (udo--git-cmd repo-root "rev-parse" "HEAD")))
         (region-text (when (use-region-p)
                        (buffer-substring-no-properties (region-beginning) (region-end))))
         (snippet (udo--buffer-snippet)))
    `((capturedAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
      (initialTask . ,(or initial-task ""))
      (bufferName . ,(buffer-name))
      (majorMode . ,(symbol-name major-mode))
      (filePath . ,(or buffer-file-name :null))
      (regionText . ,(or region-text :null))
      (lastCommand . ,(if last-command (symbol-name last-command) :null))
      (repoRoot . ,(or repo-root :null))
      (gitBranch . ,(or git-branch :null))
      (baseRev . ,(or base-rev :null))
      (messagesTail . ,(udo--messages-tail 30))
      (themeSummary . ,(udo--theme-summary))
      (bufferSnippet . ,(or snippet :null)))))

(defun udo--read-config ()
  "Read opt-in persisted `udo-config.json' (or legacy `friction-config.json')."
  (let* ((primary (expand-file-name "udo-config.json" udo-state-dir))
         (legacy (expand-file-name "friction-config.json" udo-state-dir))
         (file (if (file-exists-p primary) primary legacy))
         (parsed (when (file-exists-p file)
                   (ignore-errors
                     (with-temp-buffer
                       (insert-file-contents file)
                       (json-parse-buffer :object-type 'alist :false-object nil :null-object nil))))))
    `((backend . ,(or (alist-get 'backend parsed) "antigravity"))
      (workspaceMode . ,(or (alist-get 'workspaceMode parsed) "branch"))
      (displayMode . ,(or (alist-get 'displayMode parsed) "background"))
      (sessionMode . ,(or (alist-get 'sessionMode parsed) "auto"))
      (modelOverride . ,(or (alist-get 'modelOverride parsed) ""))
      (includeMessagesTail . ,(if (assq 'includeMessagesTail parsed) (alist-get 'includeMessagesTail parsed) t))
      (includeBufferContext . ,(if (assq 'includeBufferContext parsed) (alist-get 'includeBufferContext parsed) t))
      (allowEmacsLiveMcp . ,(if (assq 'allowEmacsLiveMcp parsed) (alist-get 'allowEmacsLiveMcp parsed) t))
      (autoPrepareReview . ,(if (assq 'autoPrepareReview parsed) (alist-get 'autoPrepareReview parsed) t))
      (extraInstructions . ,(or (alist-get 'extraInstructions parsed) "")))))

(defun udo--update-run-status (run-id new-status)
  "Update RUN-ID status in `udo-runs.json' to NEW-STATUS if present."
  (let ((file (expand-file-name "udo-runs.json" udo-state-dir)))
    (when (file-exists-p file)
      (ignore-errors
        (let* ((parsed (with-temp-buffer
                         (insert-file-contents file)
                         (json-parse-buffer :object-type 'alist :array-type 'list
                                            :false-object :false :null-object :null)))
               (runs (or (alist-get 'runs parsed) (and (listp parsed) parsed)))
               (updated (mapcar (lambda (r)
                                  (if (equal (alist-get 'id r) run-id)
                                      (append (assq-delete-all 'status (copy-alist r))
                                              `((status . ,new-status)))
                                    r))
                                runs))
               (tmp (concat file ".tmp")))
          (with-temp-file tmp
            (insert (json-serialize
                     `((format . "udo-runs/1")
                       (updatedAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
                       (runs . ,(vconcat updated)))
                     :null-object :null :false-object :false)
                    "\n"))
          (rename-file tmp file t))))))

(defun udo--record-run-file (run)
  "Prepend RUN alist into `$XDG_STATE_HOME/lifeos/udo-runs.json' atomically."
  (let* ((file (expand-file-name "udo-runs.json" udo-state-dir))
         (legacy (expand-file-name "friction-runs.json" udo-state-dir))
         (src (if (file-exists-p file) file legacy))
         (tmp (concat file ".tmp"))
         (existing
          (when (file-exists-p src)
            (ignore-errors
              (with-temp-buffer
                (insert-file-contents src)
                (let ((p (json-parse-buffer :object-type 'alist :array-type 'list
                                            :false-object :false :null-object :null)))
                  (or (alist-get 'runs p) (and (listp p) p)))))))
         (next (seq-take (cons run existing) 50)))
    (make-directory (file-name-directory file) t)
    (with-temp-file tmp
      (insert (json-serialize
               `((format . "udo-runs/1")
                 (updatedAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
                 (runs . ,(vconcat next)))
               :null-object :null :false-object :false)
              "\n"))
    (rename-file tmp file t)))

(defun udo--prepare-branch (repo-root run-id)
  "Create/switch to branch `udo/RUN-ID' in REPO-ROOT when working tree is clean.
Returns `(BRANCH . WARNING-OR-NIL)'."
  (if (not (and repo-root (file-directory-p repo-root)))
      (cons nil nil)
    (let* ((status (udo--git-cmd repo-root "status" "--porcelain"))
           (cur-branch (udo--git-cmd repo-root "rev-parse" "--abbrev-ref" "HEAD"))
           (target (format "udo/%s" run-id)))
      (if status
          (cons cur-branch
                (format "Working tree has uncommitted edits; kept branch %s (baseRev saved for Review Workbench)"
                        (or cur-branch "HEAD")))
        (let ((default-directory repo-root))
          (if (zerop (process-file "git" nil nil nil "checkout" "-b" target))
              (cons target nil)
            (cons cur-branch "Could not create udo branch; staying on current branch")))))))

(defun udo--make-agent-config (backend)
  "Return programmatic `agent-shell' config alist for BACKEND without prompts."
  (pcase backend
    ("antigravity"
     (require 'agent-shell-antigravity nil t)
     (if (fboundp 'agent-shell-antigravity-make-agent-config)
         (agent-shell-antigravity-make-agent-config)
       (error "agent-shell-antigravity is unavailable")))
    ("opencode"
     (require 'agent-shell-opencode nil t)
     (if (fboundp 'agent-shell-opencode-make-agent-config)
         (agent-shell-opencode-make-agent-config)
       (error "agent-shell-opencode is unavailable")))
    ("claude-code"
     (require 'agent-shell-anthropic nil t)
     (if (fboundp 'agent-shell-anthropic-make-claude-code-config)
         (agent-shell-anthropic-make-claude-code-config)
       (error "agent-shell-anthropic is unavailable")))
    (_
     (require 'agent-shell-antigravity nil t)
     (agent-shell-antigravity-make-agent-config))))

(defconst udo--allowed-mcp-tools
  '("emacs_status"
    "emacs_list_buffers"
    "emacs_read_buffer"
    "emacs_read_messages"
    "emacs_reload_module"
    "emacs_reload_config"
    "emacs_remount_lifeos")
  "Allowlisted non-destructive `emacs-live' MCP tools auto-approved in `udo' auto mode.")

(defun udo--permission-allowed-p (tool-call)
  "Return non-nil if TOOL-CALL is strictly within `udo's safe auto-approval allowlist.
Allows read-only actions, the 7 allowlisted `emacs-live' MCP tools, and local
non-destructive test/build/git-inspect commands.  Everything else (especially
destructive commands, network access, or unknown MCP tools) returns nil so the
user is prompted via the mode-line pill."
  (let ((kind (or (map-elt tool-call :kind) ""))
        (title (or (map-elt tool-call :title) "")))
    (cond
     ((and (stringp title)
           (string-prefix-p "MCP Tool " title))
      (member (substring title (length "MCP Tool ")) udo--allowed-mcp-tools))
     ((member kind '("read" "search" "edit")) t)
     ((and (equal kind "execute") (stringp title))
      ;; Exact commands only: a safe prefix does not make a shell program safe.
      (or (member title '("git status" "git diff" "git log" "git rev-parse HEAD" "ls"
                          "pnpm test" "pnpm check" "pnpm build"))
          (equal title
                 (format "cd %s && EMACS=%s pnpm test:elisp"
                         (expand-file-name "~/Work/effect-ui-emacs")
                         (expand-file-name "~/Work/emacs-nix/result/bin/emacs")))))
     (t nil))))

(defun udo--permission-responder (permission)
  "Buffer-local `agent-shell-permission-responder-function' for `udo' auto runs.
Auto-approves allowlisted safe calls; returns nil to fall back to user approval
for anything outside the allowlist."
  (let ((tool-call (map-elt permission :tool-call)))
    (when (udo--permission-allowed-p tool-call)
      (when-let* ((choice (seq-find (lambda (o) (equal (map-elt o :kind) "allow_once"))
                                    (map-elt permission :options))))
        (funcall (map-elt permission :respond) (map-elt choice :option-id))
        t))))

(defun udo--start-agent-shell (backend repo-root display-mode session-mode prompt &optional run-id model-override review)
  "Start an `agent-shell' session for BACKEND silently with zero popups or splits.
Uses `agent-shell--start' with `:session-strategy new' and `:new-session t' so
the interactive session-picker popup NEVER appears, `:no-focus t' when
DISPLAY-MODE is not \"side-split\", and configures Antigravity's native
`:default-config-options' to `auto' (or SESSION-MODE) so background runs do not
silently stall waiting on read-only tool approvals."
  (unless (require 'agent-shell nil t)
    (error "`agent-shell' is not installed or failed to load"))
  (let* ((workspace-dir (if (boundp 'my/current-workspace-dir)
                            my/current-workspace-dir
                          (expand-file-name "~/Work")))
         (target-cwd (file-name-as-directory
                      (or (and (stringp repo-root) (file-directory-p repo-root) repo-root)
                          (and (file-directory-p workspace-dir) workspace-dir)
                          (expand-file-name "~/"))))
         (effective-mode (if (and (stringp session-mode) (not (string-empty-p session-mode)))
                             session-mode
                           "auto"))
         (config (copy-alist (udo--make-agent-config backend)))
         (want-split (string= display-mode "side-split")))
    ;; ACP consults these functions after startup, outside this dynamic scope.
    (when (member backend '("opencode" "claude-code"))
      (let ((mode (if (equal backend "claude-code")
                      (pcase effective-mode ("plan" "plan") ((or "auto" "accept-edits") "acceptEdits") (_ "default"))
                    (if (equal effective-mode "plan") "plan" "build")))
            (defaults (alist-get :default-config-options config)))
        (setf (alist-get :default-session-mode-id config) nil
              (alist-get :default-config-options config)
              (lambda () (append (seq-remove (lambda (pair) (equal (car pair) "mode"))
                                             (and defaults (funcall defaults)))
                                 (list (cons "mode" mode)))))))
    ;; Apply per-session ACP config options for Antigravity (`mode` + optional `model`)
    ;; via a lexical closure so async ACP init receives them without mutating globals.
    (when (string= backend "antigravity")
      (let ((opts (append
                   (when (and (stringp model-override) (not (string-empty-p model-override)))
                     (list (cons "model" model-override)))
                   (list (cons "mode" effective-mode)))))
        (setf (alist-get :default-config-options config) (lambda () opts))))
    (let ((agent-buf
           (if (fboundp 'agent-shell--start)
               (agent-shell--start
                :config config
                :no-focus (not want-split)
                :new-session t
                :session-strategy 'new
                :cwd target-cwd)
             (error "`agent-shell--start' is unavailable"))))
      (unless (buffer-live-p agent-buf)
        (error "Agent shell (%s) did not create a live session buffer" backend))
      ;; Scope safe auto-approval strictly to this `udo' buffer in auto/accept-edits mode.
      (when (member effective-mode '("auto" "accept-edits"))
        (with-current-buffer agent-buf
          (setq-local agent-shell-permission-responder-function #'udo--permission-responder)))
      (setq udo--pending-approval-buffer nil)
      (let ((submitted nil)
            (attempts 0)
            (deliver nil))
        (setq deliver
              (lambda ()
                (when (and (not submitted) (buffer-live-p agent-buf))
                  (if (or (not (fboundp 'agent-shell--can-insert-into-prompt-p))
                          (agent-shell--can-insert-into-prompt-p :shell-buffer agent-buf))
                      (condition-case _err
                          (progn
                            (if (fboundp 'agent-shell-insert)
                                (agent-shell-insert
                                 :text prompt
                                 :submit t
                                 :no-focus t
                                 :shell-buffer agent-buf)
                              (with-current-buffer agent-buf
                                (goto-char (point-max))
                                (insert prompt)
                                (when (fboundp 'shell-maker-submit)
                                  (shell-maker-submit))))
                            (setq submitted t))
                        (error
                         (when (< attempts 20)
                           (setq attempts (1+ attempts))
                           (run-with-timer 1.0 nil deliver))))
                    (when (< attempts 25)
                      (setq attempts (1+ attempts))
                      (run-with-timer 1.0 nil deliver))))))
        (when (fboundp 'agent-shell-subscribe-to)
          (agent-shell-subscribe-to
           :shell-buffer agent-buf
           :event 'init-finished
           :on-event (lambda (_ev) (funcall deliver)))
          (agent-shell-subscribe-to
           :shell-buffer agent-buf
           :event 'permission-request
           :on-event (lambda (_ev)
                       (setq udo--pending-approval-buffer (buffer-name agent-buf))
                       (udo--set-mode-line "⚠ udo needs OK (click)" 'warning)
                       (message "⚠ udo needs approval — click mode-line pill or C-u C-c X → [Peek Agent].")))
          (agent-shell-subscribe-to
           :shell-buffer agent-buf
           :event 'error
           :on-event (lambda (_ev)
                       (when run-id (udo--update-run-status run-id "failed"))
                       (udo--set-mode-line "⚠ udo error (C-u C-c X)" 'error)))
          (agent-shell-subscribe-to
           :shell-buffer agent-buf
           :event 'turn-complete
           :on-event (lambda (_ev)
                       (setq udo--pending-approval-buffer nil)
                       (when run-id (udo--update-run-status run-id "ready-for-review"))
                       (udo--set-mode-line "✦ udo ready (C-u C-c X)" 'success)
                       (message "✦ udo finished — C-u C-c X to inspect or review.")
                       (when review
                         (udo--open-in-review-workbench review)
                         (setq review nil)))))
        (run-with-timer 1.0 nil deliver))
      (buffer-name agent-buf))))

(defun udo--open-in-review-workbench (args)
  "Open a `udo' run's diff in `diff-review' and launch `review-workbench'."
  (let* ((repo-root (alist-get 'repoRoot args))
         (base-rev (alist-get 'baseRev args))
         (review-file (alist-get 'reviewFilePath args)))
    (when (and (stringp review-file) (file-exists-p review-file)
               (fboundp 'review-workbench-diff-review-open))
      (review-workbench-diff-review-open review-file))
    (when (and (stringp repo-root) (file-directory-p repo-root)
               (require 'diff-review nil t)
               (fboundp 'diff-review-branch)
               (stringp base-rev) (not (string-empty-p base-rev)))
      (let ((default-directory (file-name-as-directory repo-root)))
        (ignore-errors (diff-review-branch base-rev))))
    (if (or (fboundp 'review-workbench) (require 'review-workbench nil t))
        (progn
          (review-workbench)
          (format "Opened Review Workbench%s"
                  (if (stringp base-rev)
                      (format " (base %s)" (substring base-rev 0 (min 7 (length base-rev))))
                    "")))
      (error "`review-workbench' is not available"))))

(defun udo-register-handlers ()
  "Register the 4 capability-scoped `udo.*' RPC handlers on `effect-ui-commands'."
  (require 'effect-ui-commands)
  (require 'effect-ui-protocol)

  (effect-ui-commands-register
   "udo.getContext"
   (lambda (conn req-id _mount-id _args)
     (effect-ui-protocol-send-cmd-result
      conn req-id (or udo--captured-context
                      (udo--capture-live-context "")))))

  (effect-ui-commands-register
   "udo.launchAgent"
   (lambda (conn req-id _mount-id args)
     (condition-case err
         (let* ((run-id (or (alist-get 'runId args) "udo"))
                (backend (or (alist-get 'backend args) "antigravity"))
                (ws-mode (or (alist-get 'workspaceMode args) "branch"))
                (disp-mode (or (alist-get 'displayMode args) "background"))
                (sess-mode (or (alist-get 'sessionMode args) "auto"))
                (model-override (alist-get 'modelOverride args))
                (prompt (or (alist-get 'prompt args) ""))
                (repo-root (alist-get 'repoRoot args))
                (base-rev (and (stringp repo-root)
                               (udo--git-cmd repo-root "rev-parse" "HEAD")))
                (branch-res (if (string= ws-mode "branch")
                                (udo--prepare-branch repo-root run-id)
                              (cons (and (stringp repo-root)
                                         (udo--git-cmd repo-root "rev-parse" "--abbrev-ref" "HEAD"))
                                    nil)))
                (branch (car branch-res))
                (warn-msg (cdr branch-res))
                (buf-name (udo--start-agent-shell
                           backend repo-root disp-mode sess-mode prompt run-id model-override)))
           (udo--set-mode-line (format "✦ udo (%s)" backend))
           (effect-ui-protocol-send-cmd-result
            conn req-id
            `((ok . t)
              (sessionBuffer . ,buf-name)
              (branch . ,(or branch :null))
              (baseRev . ,(or base-rev :null))
              (reviewFilePath . :null)
              (message . ,(or warn-msg
                              (format "✦ udo running in %s" buf-name))))))
       (error
        (effect-ui-protocol-send-cmd-error
         conn req-id "UDO_LAUNCH_ERROR" (error-message-string err))))))

  (effect-ui-commands-register
   "udo.openReviewWorkbench"
   (lambda (conn req-id _mount-id args)
     (condition-case err
         (effect-ui-protocol-send-cmd-result
          conn req-id (udo--open-in-review-workbench args))
       (error
        (effect-ui-protocol-send-cmd-error
         conn req-id "UDO_REVIEW_ERROR" (error-message-string err))))))

  (effect-ui-commands-register
   "udo.openAgentBuffer"
   (lambda (conn req-id _mount-id args)
     (let* ((name (alist-get 'bufferName args))
            (buf (and (stringp name) (get-buffer name))))
       (if (buffer-live-p buf)
           (progn
             (pop-to-buffer buf)
             (effect-ui-protocol-send-cmd-result conn req-id t))
         (effect-ui-protocol-send-cmd-error
          conn req-id "BUFFER_GONE" (format "Agent buffer %s is no longer open" name)))))))

;;;###autoload
(defun udo-curtain (&optional initial-task initial-tab show-levers force-restart)
  "Peek behind the curtain: open the quiet `@effect/ui-emacs' `*udo*' buffer.
Inspect active/recent runs, open diffs in `review-workbench', review queued
`udo-later' items & digest, or pull opt-in `agent-shell' levers.
When `*udo*' is already live and no override args or FORCE-RESTART are given,
focus it immediately without a cold Node restart."
  (interactive)
  (setq udo--captured-context (udo--capture-live-context initial-task))
  (let* ((live-proc (and udo--connection
                         (effect-ui-connection-process udo--connection)))
         (already-live (and live-proc
                            (process-live-p live-proc)
                            (get-buffer "*udo*"))))
    (if (and already-live
             (not force-restart)
             (not initial-task)
             (not initial-tab)
             (not show-levers))
        (pop-to-buffer "*udo*")
      (let ((entry (expand-file-name "src/UdoDaemon.ts" udo-package-root)))
        (unless (and (require 'effect-ui nil t)
                     (fboundp 'effect-ui-commands-register)
                     (file-exists-p entry))
          (user-error "udo curtain unavailable (check `effect-ui' and %s)" entry))
        (udo-register-handlers)
        (when (and live-proc (process-live-p live-proc))
          (if (fboundp 'effect-ui-stop)
              (effect-ui-stop udo--connection)
            (delete-process live-proc)))
        (let* ((default-directory udo-package-root)
               (process-environment
                (append
                 (when initial-tab
                   (list (format "UDO_INITIAL_TAB=%s" initial-tab)))
                 (when show-levers
                   (list "UDO_SHOW_LEVERS=1"))
                 process-environment))
               (node-bin (udo--resolve-node)))
          (setq udo--connection
                (effect-ui-start-process
                 "udo"
                 (list node-bin entry "--stdio"))))))))

;;;###autoload
(defun udo (&optional arg)
  "Un-interactively DO things quietly in the background (`C-u' peeks behind the curtain).

Without prefix ARG: 1-line minibuffer prompt → silently captures context &
`baseRev', starts your saved `agent-shell' backend in the background (zero
splits, zero popups), and records the run for later inspection in
`review-workbench'.

With prefix ARG (`C-u C-c X'): opens `*udo*' (`udo-curtain') to peek at runs,
inspect diffs, check `udo-later', or pull opt-in `agent-shell' levers."
  (interactive "P")
  (if arg
      (udo-curtain nil "curtain" nil)
    (udo--dispatch (udo--read-input "udo (C-u for curtain/levers): "))))

(defun udo--dispatch (input &optional park category)
  (let* ((inv (udo--inventory))
         (parsed (udo--parser `((op . "parse") (input . ,input) (inventory . ,inv))))
         (repo (alist-get 'repo parsed))
         (target (and (stringp repo) (expand-file-name repo "~/Work/")))
         (parsed (if (not target) parsed
                   (udo--parser `((op . "parse") (input . ,input) (inventory . ,(udo--inventory target))))))
         (task (alist-get 'task parsed))
         (cfg (udo--read-config))
         (ctx (udo--capture-live-context task))
         (attachments (udo--attachments (alist-get 'mentions parsed) (alist-get 'includeBufferContext cfg))))
    (when (string-blank-p task) (user-error "Give udo a task alongside the directives"))
    (when target
      (unless (equal (file-truename target)
                     (when-let* ((root (udo--git-cmd target "rev-parse" "--show-toplevel"))) (file-truename root)))
        (user-error "Target is no longer a repository"))
      (setf (alist-get 'repoRoot ctx) target
            (alist-get 'baseRev ctx) (or (udo--git-cmd target "rev-parse" "HEAD") :null)
            (alist-get 'gitBranch ctx) (or (udo--git-cmd target "rev-parse" "--abbrev-ref" "HEAD") :null)))
    (dolist (pair (alist-get 'overrides parsed))
      (setf (alist-get (car pair) cfg) (cdr pair)))
    (dolist (key '(includeBufferContext includeMessagesTail autoPrepareReview allowEmacsLiveMcp))
      (unless (alist-get key cfg) (setf (alist-get key cfg) :false)))
    (if (or park (eq t (alist-get 'later parsed)))
        (udo--queue-request task category ctx (cons (cons 'attachments attachments) parsed))
      (let* ((run-id (format "udo-%s-%04x"
                             (format-time-string "%Y%m%d-%H%M%S")
                             (random 65536)))
             (backend (alist-get 'backend cfg))
             (ws-mode (alist-get 'workspaceMode cfg))
             (disp-mode (alist-get 'displayMode cfg))
             (sess-mode (alist-get 'sessionMode cfg))
             (repo-root (let ((r (alist-get 'repoRoot ctx)))
                          (and (stringp r) r)))
             (base-rev (let ((r (alist-get 'baseRev ctx)))
                         (and (stringp r) r)))
             (prompt (udo--parser `((op . "compile") (id . ,run-id) (ctx . ,ctx) (cfg . ,cfg)
                                    (task . ,task) (instructions . ,(alist-get 'instructions parsed))
                                    (attachments . ,attachments))))
             (branch-res (if (string= ws-mode "branch")
                             (udo--prepare-branch repo-root run-id)
                           (cons (let ((b (alist-get 'gitBranch ctx)))
                                   (and (stringp b) b))
                                 nil)))
             (branch (car branch-res))
             (model-override (alist-get 'modelOverride cfg))
             (buf-name (udo--start-agent-shell
                        backend repo-root disp-mode sess-mode prompt run-id model-override
                        (when (eq t (alist-get 'autoOpenReview parsed)) ctx))))
        (udo--record-run-file
         `((id . ,run-id)
           (createdAt . ,(format-time-string "%Y-%m-%dT%H:%M:%S%z"))
           (note . ,(string-trim task))
           (backend . ,backend)
           (workspaceMode . ,ws-mode)
           (displayMode . ,disp-mode)
           (repoRoot . ,(or repo-root :null))
           (baseRev . ,(or base-rev :null))
           (branch . ,(or branch :null))
           (sessionBuffer . ,(or buf-name :null))
           (reviewFilePath . :null)
           (status . "running")))
        (udo--set-mode-line (format "✦ udo (%s)" backend))
        (message "✦ udo running quietly (%s) — C-u C-c X to peek behind the curtain or review later."
                 run-id)))))

(defun udo--write-config-updates (updates)
  "Persist UPDATES alist into `$XDG_STATE_HOME/lifeos/udo-config.json' atomically."
  (let* ((file (expand-file-name "udo-config.json" udo-state-dir))
         (tmp (concat file ".tmp"))
         (cfg (copy-alist (udo--read-config)))
         (merged nil))
    (dolist (pair updates)
      (setq cfg (append (assq-delete-all (car pair) cfg) (list pair))))
    (setq merged
          `((backend . ,(or (alist-get 'backend cfg) "antigravity"))
            (workspaceMode . ,(or (alist-get 'workspaceMode cfg) "branch"))
            (displayMode . ,(or (alist-get 'displayMode cfg) "background"))
            (sessionMode . ,(or (alist-get 'sessionMode cfg) "auto"))
            (modelOverride . ,(or (alist-get 'modelOverride cfg) ""))
            (includeMessagesTail . ,(if (alist-get 'includeMessagesTail cfg) t :false))
            (includeBufferContext . ,(if (alist-get 'includeBufferContext cfg) t :false))
            (allowEmacsLiveMcp . ,(if (alist-get 'allowEmacsLiveMcp cfg) t :false))
            (autoPrepareReview . ,(if (if (assq 'autoPrepareReview cfg)
                                          (alist-get 'autoPrepareReview cfg)
                                        t)
                                      t :false))
            (extraInstructions . ,(or (alist-get 'extraInstructions cfg) ""))))
    (make-directory (file-name-directory file) t)
    (with-temp-file tmp
      (insert (json-serialize merged :null-object :null :false-object :false) "\n"))
    (rename-file tmp file t)
    merged))

;;;###autoload
(defun udo-set-agent (backend)
  "Set the default `udo' agent BACKEND (`antigravity', `opencode', or `claude-code')."
  (interactive
   (let ((cur (alist-get 'backend (udo--read-config))))
     (list (completing-read
            (format "udo default agent (current: %s): " cur)
            '("opencode" "claude-code" "antigravity")
            nil t nil nil cur))))
  (udo--write-config-updates `((backend . ,backend)))
  (message "udo default agent set to %s (saved to udo-config.json)." backend))

;;;###autoload
(defun udo-set-mode (mode)
  "Set the default `udo' session MODE (`auto', `accept-edits', `default', `code', `plan')."
  (interactive
   (let ((cur (alist-get 'sessionMode (udo--read-config))))
     (list (completing-read
            (format "udo default mode (current: %s): " cur)
            '("auto" "accept-edits" "default" "code" "plan")
            nil t nil nil cur))))
  (udo--write-config-updates `((sessionMode . ,mode)))
  (message "udo default mode set to %s." mode))

;;;###autoload
(defun udo-set-display (display)
  "Set the default `udo' DISPLAY mode (`background' or `side-split')."
  (interactive
   (let ((cur (alist-get 'displayMode (udo--read-config))))
     (list (completing-read
            (format "udo display mode (current: %s): " cur)
            '("background" "side-split")
            nil t nil nil cur))))
  (udo--write-config-updates `((displayMode . ,display)))
  (message "udo display mode set to %s." display))

;;;###autoload
(defun udo-set-workspace (workspace)
  "Set the default `udo' WORKSPACE mode (`branch' or `current')."
  (interactive
   (let ((cur (alist-get 'workspaceMode (udo--read-config))))
     (list (completing-read
            (format "udo workspace mode (current: %s): " cur)
            '("branch" "current")
            nil t nil nil cur))))
  (udo--write-config-updates `((workspaceMode . ,workspace)))
  (message "udo workspace mode set to %s." workspace))

;;;###autoload
(defun udo-digest ()
  "Open `*udo*' on the Later & Autonomous Digest tab."
  (interactive)
  (udo-curtain nil "later" nil))

;; -----------------------------------------------------------------------------
;; Clean Compatibility Aliases (existing LifeOS & test hooks)
;; -----------------------------------------------------------------------------

(defalias 'my/log-friction #'udo-later)
(defalias 'my/friction-capture #'udo-later)
(defalias 'my/fix-friction #'udo)
(defalias 'my/friction-curtain #'udo-curtain)
(defalias 'my/friction-inspect-runs #'udo-curtain)
(defalias 'my/friction-morning-digest #'udo-digest)
(defalias 'my/friction-queue-file #'udo-queue-file)
(defalias 'my/friction-digest-file #'udo-digest-file)
(defalias 'my/friction-attention-available-p #'udo-attention-available-p)
(defalias 'my/friction-read-queue #'udo-read-queue)
(defalias 'my/friction-read-digest #'udo-read-digest)
(defalias 'my/friction--write-digest #'udo--write-digest)
(defalias 'my/friction-unread-digest-items #'udo-unread-digest-items)
(defalias 'my/friction-digest-summary #'udo-digest-summary)
(defalias 'my/friction-acknowledge-item #'udo-acknowledge-item)
(defalias 'my/friction-answer-followup #'udo-answer-followup)
(defalias 'my/friction-register-handlers #'udo-register-handlers)
(defalias 'my/friction--capture-live-context #'udo--capture-live-context)
(defalias 'my/friction--read-config #'udo--read-config)
(defalias 'my/friction--start-agent-shell #'udo--start-agent-shell)

(provide 'agents-udo)
(provide 'agents-friction-log)
;;; agents/udo.el ends here
