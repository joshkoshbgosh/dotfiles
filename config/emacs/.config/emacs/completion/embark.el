;; -*- lexical-binding: t -*-
;;; completion/embark.el --- embark actions in floating vertico-posframe

(defvar my/embark--current-target-prompt nil
  "Formatted summary of the current Embark target for the completing-read prompt.")

(defun my/embark-target-prompt-indicator ()
  "Capture the formatted Embark target summary for the floating prompt.
Unlike `embark-verbose-indicator', this never splits or overtakes a window;
paired with `embark-completing-read-prompter', actions appear inside the
centered `vertico-posframe' overlay just like `M-x'."
  (lambda (&optional keymap targets _prefix)
    (if (null keymap)
        (setq my/embark--current-target-prompt nil)
      (setq my/embark--current-target-prompt
            (substring-no-properties
             (embark--format-targets
              (car targets) (cdr targets)
              (eq (lookup-key keymap [13]) #'embark-done)))))))

(defun my/embark--prompt-with-target (orig-fun &rest args)
  "Inject the current Embark target into `embark-completing-read-prompter'."
  (if (and (stringp my/embark--current-target-prompt)
           (not (string-empty-p my/embark--current-target-prompt)))
      (let ((orig-cr (symbol-function 'completing-read))
            (label my/embark--current-target-prompt))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt &rest rest)
                     (apply orig-cr
                            (if (equal prompt "Command: ")
                                (format "%s — Action: " label)
                              prompt)
                            rest))))
          (apply orig-fun args)))
    (apply orig-fun args)))

(use-package embark
  :bind (("C-." . embark-act)
         ("C-;" . embark-dwim))
  :init
  ;; Open Embark actions in the same floating `vertico-posframe' overlay as M-x
  ;; (fuzzy-searchable, scrollable, with live full-docstring preview).
  ;; Press `@' inside the prompt if you want single-keystroke keymap dispatch,
  ;; or `C-.' to cycle targets at point.
  (setq embark-prompter #'embark-completing-read-prompter
        embark-indicators
        '(my/embark-target-prompt-indicator
          embark-highlight-indicator
          embark-isearch-highlight-indicator)
        ;; Pressing C-h after any prefix key opens searchable bindings in
        ;; vertico-posframe instead of a cramped help buffer.
        prefix-help-command #'embark-prefix-help-command)
  (add-to-list 'display-buffer-alist
               '("\\`\\*Embark Collect \\(Live\\|Completions\\)\\*"
                 t
                 (window-parameters (mode-line-format . none))))

  :config
  (require 'cl-lib)
  (advice-add 'embark-completing-read-prompter :around
              #'my/embark--prompt-with-target)
  ;; Add magit-status action for files/directories
  (define-key embark-file-map (kbd "g") #'magit-status)
  ;; Bind any M-x command permanently without disrupting flow (C-. K)
  (define-key embark-command-map (kbd "K") #'my/quick-bind-command)
  ;; Bind C-. in Embark Collect buffers to match the global `embark-act' key.
  (define-key embark-collect-mode-map (kbd "C-.") #'embark-act))
