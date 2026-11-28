;; -*- lexical-binding: t -*-
;;; core/which-key.el --- keybinding discoverability in a floating posframe

(defcustom my/which-key-use-posframe t
  "When non-nil, render `which-key' in a floating centered posframe overlay.
Falls back automatically to a bottom side window in terminal frames."
  :type 'boolean
  :group 'which-key)

(defun my/which-key--posframe-active-p ()
  "Return non-nil when `which-key' should display in a posframe."
  (and my/which-key-use-posframe
       (require 'posframe nil t)
       (fboundp 'posframe-workable-p)
       (posframe-workable-p)))

(defun my/which-key--posframe-max-dimensions (_selected-window-width)
  "Return generous `(MAX-HEIGHT . MAX-WIDTH)' for the floating `which-key' popup."
  (if (my/which-key--posframe-active-p)
      (cons (max 12 (min 28 (floor (* (frame-height) 0.65))))
            (max 60 (min 120 (floor (* (frame-width) 0.85)))))
    (which-key--side-window-max-dimensions)))

(defun my/which-key--posframe-border-color ()
  "Return a border color matching `vertico-posframe' when available."
  (or (and (facep 'vertico-posframe-border)
           (let ((bg (face-attribute 'vertico-posframe-border :background nil t)))
             (and (stringp bg) (not (equal bg "unspecified")) bg)))
      (face-attribute 'shadow :foreground nil t)
      "gray50"))

(defun my/which-key--posframe-show (act-popup-dim)
  "Display `which-key--buffer' in a centered posframe with ACT-POPUP-DIM.
Falls back to `which-key--show-buffer-side-window' when posframe is unavailable."
  (if (my/which-key--posframe-active-p)
      (let* ((height (car act-popup-dim))
             (width (cdr act-popup-dim))
             (hint (propertize "\n C-h: search & scroll all bindings in popup"
                               'face 'shadow)))
        (when (buffer-live-p which-key--buffer)
          (with-current-buffer which-key--buffer
            (let ((inhibit-read-only t))
              (save-excursion
                (goto-char (point-max))
                (unless (save-excursion
                          (goto-char (point-min))
                          (search-forward "search & scroll all bindings" nil t))
                  (insert hint)))))
          (posframe-show
           which-key--buffer
           :poshandler #'posframe-poshandler-frame-center
           :width (max 48 (+ width 4))
           :height (+ height 2)
           :left-fringe 12
           :right-fringe 12
           :border-width 2
           :border-color (my/which-key--posframe-border-color)
           :background-color (face-attribute 'default :background nil t)
           :foreground-color (face-attribute 'default :foreground nil t)
           :lines-truncate t
           :respect-header-line nil
           :respect-mode-line nil
           :override-parameters '((no-accept-focus . t)
                                  (cursor-type . nil)
                                  (auto-hide-function . ignore)))))
    (which-key--show-buffer-side-window act-popup-dim)))

(defun my/which-key--posframe-hide ()
  "Hide the `which-key' posframe or fallback side window.
Never call `which-key--hide-buffer-side-window' while a posframe holds
`which-key--buffer': its `quit-windows-on' finds the dedicated posframe
child frame and invokes `frame-auto-hide-function' (`iconify-frame'),
which on macOS miniaturizes the parent Emacs frame into the Dock."
  (if (my/which-key--posframe-active-p)
      (when (and (fboundp 'posframe-hide)
                 (boundp 'which-key--buffer)
                 (buffer-live-p which-key--buffer))
        (posframe-hide which-key--buffer))
    (when (and (fboundp 'posframe-delete-frame)
               (boundp 'which-key--buffer)
               (buffer-live-p which-key--buffer))
      (posframe-delete-frame which-key--buffer))
    (which-key--hide-buffer-side-window)))

(defun my/which-key-posframe-toggle ()
  "Toggle floating posframe display for `which-key'."
  (interactive)
  (setq my/which-key-use-posframe (not my/which-key-use-posframe))
  (if my/which-key-use-posframe
      (which-key--hide-buffer-side-window)
    (when (and (fboundp 'posframe-delete-frame)
               (boundp 'which-key--buffer)
               (buffer-live-p which-key--buffer))
      (posframe-delete-frame which-key--buffer)))
  (my/which-key--posframe-hide)
  (message "which-key posframe %s"
           (if my/which-key-use-posframe "enabled" "disabled (using side-window)")))

(use-package which-key
  :demand t
  :init
  (setq which-key-idle-delay 0.30
        which-key-idle-secondary-delay 0.05
        which-key-sort-order #'which-key-key-order
        which-key-show-remaining-keys t
        which-key-show-prefix 'top
        which-key-max-description-length 36
        which-key-add-column-padding 2
        ;; Let C-h after a prefix invoke `prefix-help-command'
        ;; (`embark-prefix-help-command') to open searchable, scrollable
        ;; bindings in `vertico-posframe' instead of awkward C-h n/p paging.
        which-key-use-C-h-commands nil
        which-key-popup-type 'custom
        which-key-custom-popup-max-dimensions-function
        #'my/which-key--posframe-max-dimensions
        which-key-custom-show-popup-function #'my/which-key--posframe-show
        which-key-custom-hide-popup-function #'my/which-key--posframe-hide)
  :config
  ;; Purge any stale which-key posframe on config reload (e.g. an older
  ;; child frame lacking `auto-hide-function' on macOS).
  (when (and (fboundp 'posframe-delete-frame)
             (boundp 'which-key--buffer)
             (buffer-live-p which-key--buffer))
    (posframe-delete-frame which-key--buffer))
  (which-key-mode 1))
