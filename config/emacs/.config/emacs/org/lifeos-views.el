;; -*- lexical-binding: t -*-
;;; org/lifeos-views.el --- LifeOS Command Center entry points (100% @effect/ui-emacs)

;;; Commentary:
;; Routes all LifeOS lens entry points (`my/lifeos-command-center',
;; `my/lifeos-views-open-groom', `my/lifeos-views-open-specs',
;; `my/lifeos-views-open-agents') directly to `*LifeOS Home*' powered by
;; `@effect/ui-emacs' (`org/lifeos-home.el'). `vui.el' has been retired.

;;; Code:

(require 'lifeos-home)

;;;###autoload
(defun my/lifeos-command-center (&optional lens _db-id _view-id _buffer-name)
  "Open the `@effect/ui-emacs' LifeOS Home & Command Center for LENS."
  (interactive)
  (pcase lens
    ('groom (my/lifeos-home 'groom))
    ('ask (my/lifeos-home 'ask))
    ('projects (my/lifeos-home 'all 'projects))
    ('specs (my/lifeos-home 'all 'specs))
    ('agents (my/lifeos-home 'all 'agents))
    ('tasks (my/lifeos-home 'all 'tasks))
    (_ (my/lifeos-home 'start))))

;;;###autoload
(defun my/lifeos-views-open-groom ()
  "Open the `@effect/ui-emacs' `Groom (+Clarity)' lens."
  (interactive)
  (my/lifeos-home 'groom))

;;;###autoload
(defun my/lifeos-views-open-specs ()
  "Open the `@effect/ui-emacs' global Spec Kit lens."
  (interactive)
  (my/lifeos-home 'all 'specs))

;;;###autoload
(defun my/lifeos-views-open-agents ()
  "Open the `@effect/ui-emacs' Agents & Delegations lens."
  (interactive)
  (my/lifeos-home 'all 'agents))

(provide 'lifeos-views)
;;; org/lifeos-views.el ends here
