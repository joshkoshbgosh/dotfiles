;; -*- lexical-binding: t -*-
;;; completion/vertico-posframe.el --- vertico in a child frame + live docstring preview

;; `:after vertico' on its own does not load the package: use-package only
;; defers the `:config' block, so the mode is never turned on.  `:demand t' is
;; what makes it actually load once vertico is available.
;;
;; Child frames are fine on this setup: the Emacs binary is the X11/GTK3 build
;; running under XWayland, where a child frame is a real X child window of the
;; Emacs frame and the compositor never has to manage it.
;;
;; `my/toggle-vertico-posframe' and `my/vertico-doc-preview-toggle' (`M-d' in
;; the minibuffer) stay as quick escape hatches.

(defconst my/vertico-doc-preview-buffer " *vertico-doc-preview*"
  "Buffer used for the live wrapped docstring preview posframe.")

(defcustom my/vertico-doc-preview-delay 0.10
  "Idle delay in seconds before refreshing the live docstring preview."
  :type 'number
  :group 'vertico-posframe)

(defcustom my/vertico-doc-preview-max-height 12
  "Maximum number of lines displayed in the live docstring preview posframe."
  :type 'integer
  :group 'vertico-posframe)

(defvar my/vertico-doc-preview--timer nil
  "Debounce timer for updating the live docstring preview posframe.")

(defvar my/vertico-doc-preview--last-key nil
  "Last `(CATEGORY . CANDIDATE)' rendered in the docstring preview.")

(defun my/vertico-posframe-width-for-frame ()
  "Return a responsive `vertico-posframe' width for the current frame."
  (min 120 (max 72 (floor (* (frame-width) 0.78)))))

(defun my/vertico-posframe-size (buffer)
  "Compute responsive posframe dimensions for BUFFER."
  (let* ((w (my/vertico-posframe-width-for-frame))
         (min-h (or (buffer-local-value 'vertico-posframe-min-height buffer)
                    (1+ (or (bound-and-true-p vertico-count) 10)))))
    (list :height (buffer-local-value 'vertico-posframe-height buffer)
          :width w
          :min-height min-h
          :min-width w)))

(defun my/vertico-posframe-poshandler (info)
  "Position `vertico-posframe' horizontally centered in the upper-middle frame.
Leaving space below ensures the companion docstring preview posframe fits
cleanly beneath the candidate list without clipping off the bottom edge."
  (let* ((parent-w (plist-get info :parent-frame-width))
         (parent-h (plist-get info :parent-frame-height))
         (posframe-w (plist-get info :posframe-width))
         (x (max 0 (/ (- parent-w posframe-w) 2)))
         (y (max 16 (round (* parent-h 0.14)))))
    (cons x y)))

(defun my/vertico-doc-preview--strip-advice-doc (doc)
  "Remove leading advice annotations from DOC string."
  (when (stringp doc)
    (save-match-data
      (if (string-match
           "\\`\\(?:\\(?:This function has \\)?\\(?::before\\|:after\\|:around\\|:override\\|:before-while\\|:before-until\\|:after-while\\|:after-until\\|:filter-args\\|:filter-return\\) advice: .*\n\\)+\n"
           doc)
          (substring doc (match-end 0))
        doc))))

(defun my/vertico-doc-preview--category ()
  "Return the completion category of the active minibuffer, or nil."
  (when (and (minibufferp) minibuffer-completion-table)
    (let* ((meta (completion-metadata
                  (buffer-substring-no-properties
                   (minibuffer-prompt-end)
                   (max (minibuffer-prompt-end) (point)))
                  minibuffer-completion-table
                  minibuffer-completion-predicate))
           (cat (completion-metadata-get meta 'category)))
      (or cat
          (when (fboundp 'marginalia--classify-by-prompt)
            (ignore-errors (marginalia--classify-by-prompt)))))))

(defun my/vertico-doc-preview--candidate-symbol (cand category)
  "Resolve Vertico candidate CAND in CATEGORY to `(SYMBOL . KIND)', or nil."
  (when (and (stringp cand) (not (string-empty-p cand)))
    (cond
     ((eq category 'embark-keybinding)
      (let ((cmd (get-text-property 0 'embark-command cand)))
        (when (and (symbolp cmd) (not (eq cmd 'nil)))
          (cons cmd 'command))))
     ((eq category 'multi-category)
      (when-let* ((mc (get-text-property 0 'multi-category cand)))
        (my/vertico-doc-preview--candidate-symbol (cdr mc) (car mc))))
     ((memq category '(command function minor-mode))
      (when-let* ((sym (intern-soft cand)))
        (and (fboundp sym) (cons sym category))))
     ((eq category 'variable)
      (when-let* ((sym (intern-soft cand)))
        (and (boundp sym) (cons sym 'variable))))
     ((eq category 'face)
      (when-let* ((sym (intern-soft cand)))
        (and (facep sym) (cons sym 'face))))
     ((eq category 'symbol)
      (when-let* ((sym (intern-soft cand)))
        (cond ((fboundp sym) (cons sym (if (commandp sym) 'command 'function)))
              ((boundp sym) (cons sym 'variable))
              ((facep sym) (cons sym 'face)))))
     ;; Fallback for M-x / execute-extended-command when category metadata is nil
     ((memq this-command '(execute-extended-command
                           execute-extended-command-for-buffer))
      (when-let* ((sym (intern-soft cand)))
        (and (fboundp sym) (cons sym 'command)))))))

(defun my/vertico-doc-preview--format (sym kind)
  "Build a propertized multi-line documentation preview string for SYM of KIND."
  (let* ((doc
          (cond
           ((memq kind '(command function minor-mode))
            (my/vertico-doc-preview--strip-advice-doc
             (or (ignore-errors (documentation sym))
                 (and (keymapp sym) (boundp sym)
                      (documentation-property sym 'variable-documentation)))))
           ((eq kind 'variable)
            (ignore-errors (documentation-property sym 'variable-documentation)))
           ((eq kind 'face)
            (ignore-errors (documentation-property sym 'face-documentation)))))
         (keys (and (commandp sym)
                    (let ((k (where-is-internal sym nil 'first-only)))
                      (and k (key-description k)))))
         (arglist (and (memq kind '(command function))
                       (fboundp sym)
                       (ignore-errors
                         (let ((args (help-function-arglist sym t)))
                           (when (and args (not (stringp args)))
                             (format "%S" args))))))
         (source (when-let* ((file (ignore-errors (find-lisp-object-file-name sym (if (eq kind 'variable) 'defvar (symbol-function sym))))))
                   (file-name-nondirectory (if (stringp file) file ""))))
         (header
          (string-join
           (delq nil
                 (list (propertize (symbol-name sym)
                                   'face (if (eq kind 'variable)
                                             'font-lock-variable-name-face
                                           'font-lock-function-name-face))
                       (when keys
                         (propertize (format "[%s]" keys)
                                     'face 'font-lock-keyword-face))
                       (when arglist
                         (propertize arglist 'face 'shadow))
                       (when (and source (not (string-empty-p source)))
                         (propertize (concat "· " source) 'face 'shadow))))
           "  ")))
    (when (and (stringp doc) (not (string-empty-p (string-trim doc))))
      (concat header "\n"
              (propertize (make-string 60 ?─) 'face 'shadow) "\n"
              (string-trim-right doc)))))

(defun my/vertico-doc-preview--poshandler (info)
  "Place the docstring preview directly below `vertico-posframe'."
  (let* ((vbuf (bound-and-true-p vertico-posframe--buffer))
         (vframe (and (buffer-live-p vbuf)
                      (buffer-local-value 'posframe--frame vbuf)))
         (parent-w (plist-get info :parent-frame-width))
         (parent-h (plist-get info :parent-frame-height))
         (doc-w (plist-get info :posframe-width))
         (doc-h (plist-get info :posframe-height)))
    (if (and (frame-live-p vframe) (frame-visible-p vframe))
        (let* ((vpos (frame-position vframe))
               (vx (car vpos))
               (vy (cdr vpos))
               (vh (frame-pixel-height vframe))
               (y-below (+ vy vh 8))
               (y (if (<= (+ y-below doc-h) (- parent-h 12))
                      y-below
                    (max 8 (- vy doc-h 8)))))
          (cons vx y))
      (cons (max 0 (/ (- parent-w doc-w) 2))
            (max 0 (round (* parent-h 0.55)))))))

(defun my/vertico-doc-preview--hide ()
  "Hide the live docstring preview posframe and cancel pending timers."
  (when (timerp my/vertico-doc-preview--timer)
    (cancel-timer my/vertico-doc-preview--timer)
    (setq my/vertico-doc-preview--timer nil))
  (setq my/vertico-doc-preview--last-key nil)
  (when (and (fboundp 'posframe-hide)
             (get-buffer my/vertico-doc-preview-buffer))
    (posframe-hide my/vertico-doc-preview-buffer)))

(defun my/vertico-doc-preview--text-for-candidate (cand category)
  "Return preview text for Vertico CAND in CATEGORY, or nil."
  (cond
   ((eq category 'effect-ui-choice)
    (when-let* ((metadata (completion-metadata "" minibuffer-completion-table
                                               minibuffer-completion-predicate))
                (describe (completion-metadata-get metadata 'effect-ui-description))
                (text (funcall describe cand)))
      (concat cand "\n\n" text)))
   ((and (eq category 'space-tree-node)
         (fboundp 'my/lifeos-workspace--format-preview))
    (my/lifeos-workspace--format-preview cand))
   (t
    (when-let* ((resolved (my/vertico-doc-preview--candidate-symbol
                           cand category)))
      (my/vertico-doc-preview--format (car resolved) (cdr resolved))))))

(defun my/vertico-doc-preview--render-now ()
  "Render the docstring or workspace preview for the highlighted candidate."
  (setq my/vertico-doc-preview--timer nil)
  (if (not (and (bound-and-true-p my/vertico-doc-preview-mode)
                (minibufferp)
                (fboundp 'vertico--candidate)
                (fboundp 'vertico-posframe-mode-workable-p)
                (vertico-posframe-mode-workable-p)))
      (my/vertico-doc-preview--hide)
    (let* ((category (my/vertico-doc-preview--category))
           (cand (ignore-errors (vertico--candidate)))
           (key (cons category cand)))
      (unless (equal key my/vertico-doc-preview--last-key)
        (setq my/vertico-doc-preview--last-key key)
        (let ((text (my/vertico-doc-preview--text-for-candidate cand category)))
          (if (not text)
              (when (get-buffer my/vertico-doc-preview-buffer)
                (posframe-hide my/vertico-doc-preview-buffer))
            (let* ((width (my/vertico-posframe-width-for-frame))
                   (buf (get-buffer-create my/vertico-doc-preview-buffer))
                   (lines (with-current-buffer buf
                            (let ((inhibit-read-only t))
                              (erase-buffer)
                              (insert text)
                              (setq-local word-wrap t)
                              (setq-local truncate-lines nil)
                              (setq-local cursor-type nil)
                              (goto-char (point-min))
                              ;; Estimate wrapped line count cleanly.
                              (let ((count 0))
                                (save-excursion
                                  (while (not (eobp))
                                    (let ((len (- (line-end-position)
                                                  (line-beginning-position))))
                                      (setq count (+ count (max 1 (ceiling (/ (float (max 1 len))
                                                                              (max 20 (- width 4)))))))
                                    (forward-line 1))))
                                count))))
                   (height (min my/vertico-doc-preview-max-height
                                (max 4 (+ lines 1))))
                   (scrollable (> lines my/vertico-doc-preview-max-height)))
              (with-current-buffer buf
                (setq-local header-line-format
                            (when scrollable
                              (propertize
                               " C-M-v / M-] scroll down · C-M-S-v / M-[ scroll up · M-d hide"
                               'face 'shadow))))
              (with-selected-window (vertico-posframe-last-window)
                (posframe-show
                 buf
                 :poshandler #'my/vertico-doc-preview--poshandler
                 :width width
                 :height (if scrollable (1+ height) height)
                 :left-fringe 8
                 :right-fringe 8
                 :border-width 2
                 :border-color (vertico-posframe--get-border-color)
                 :background-color (face-attribute 'vertico-posframe :background nil t)
                 :foreground-color (face-attribute 'vertico-posframe :foreground nil t)
                 :lines-truncate nil
                 :respect-header-line scrollable
                 :respect-mode-line nil
                 :hidehandler #'vertico-posframe-hidehandler
                 :override-parameters '((no-accept-focus . t)
                                        (cursor-type . nil)
                                        (auto-hide-function . ignore)))))))))))

(defun my/vertico-doc-preview--schedule (&rest _)
  "Schedule a debounced refresh of the docstring preview posframe."
  (when (timerp my/vertico-doc-preview--timer)
    (cancel-timer my/vertico-doc-preview--timer))
  (when (and (bound-and-true-p my/vertico-doc-preview-mode)
             (minibufferp)
             (fboundp 'vertico-posframe-mode-workable-p)
             (vertico-posframe-mode-workable-p))
    (setq my/vertico-doc-preview--timer
          (run-with-idle-timer my/vertico-doc-preview-delay nil
                               #'my/vertico-doc-preview--render-now))))

(defun my/vertico-doc-preview-toggle ()
  "Toggle the live docstring preview posframe during completion."
  (interactive)
  (if (bound-and-true-p my/vertico-doc-preview-mode)
      (progn
        (my/vertico-doc-preview-mode -1)
        (message "Docstring preview hidden (M-d to show)"))
    (my/vertico-doc-preview-mode 1)
    (setq my/vertico-doc-preview--last-key nil)
    (my/vertico-doc-preview--render-now)))

(defun my/vertico-doc-preview--scroll (direction)
  "Scroll the live docstring preview posframe in DIRECTION (`up' or `down')."
  (when-let* ((buf (get-buffer my/vertico-doc-preview-buffer)))
    (when (fboundp 'posframe-funcall)
      (posframe-funcall
       buf
       (lambda ()
         (ignore-errors
           (if (eq direction 'up)
               (scroll-up-command 4)
             (scroll-down-command 4))))))))

(defun my/vertico-doc-preview-scroll-up ()
  "Scroll the live docstring preview posframe downward (toward more text)."
  (interactive)
  (my/vertico-doc-preview--scroll 'up))

(defun my/vertico-doc-preview-scroll-down ()
  "Scroll the live docstring preview posframe upward (toward the top)."
  (interactive)
  (my/vertico-doc-preview--scroll 'down))

(define-minor-mode my/vertico-doc-preview-mode
  "Show a live word-wrapped docstring preview posframe beneath `vertico-posframe'."
  :global t
  :group 'vertico-posframe
  (if my/vertico-doc-preview-mode
      (progn
        (advice-add 'vertico--exhibit :after #'my/vertico-doc-preview--schedule)
        (add-hook 'minibuffer-exit-hook #'my/vertico-doc-preview--hide))
    (advice-remove 'vertico--exhibit #'my/vertico-doc-preview--schedule)
    (remove-hook 'minibuffer-exit-hook #'my/vertico-doc-preview--hide)
    (my/vertico-doc-preview--hide)))

(use-package vertico-posframe
  :after vertico
  :demand t
  :init
  (setq vertico-posframe-parameters
        '((left-fringe . 8)
          (right-fringe . 8)
          (auto-hide-function . ignore))
        vertico-posframe-poshandler #'my/vertico-posframe-poshandler
        vertico-posframe-size-function #'my/vertico-posframe-size)
  :config
  (vertico-posframe-mode 1)
  (my/vertico-doc-preview-mode 1))

(defun my/toggle-vertico-posframe ()
  "Toggle vertico-posframe on/off."
  (interactive)
  (if vertico-posframe-mode
      (progn
        (vertico-posframe-mode -1)
        (my/vertico-doc-preview--hide))
    (vertico-posframe-mode 1)))
