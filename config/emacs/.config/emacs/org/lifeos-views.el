;; -*- lexical-binding: t -*-
;;; org/lifeos-views.el --- Multi-lens LifeOS Command Center entry points (`C-c d')

;;; Commentary:
;; User-facing commands for launching the Notion-style `vui.el' LifeOS Command
;; Center across 7 mental-context lenses:
;;   - `my/lifeos-command-center' (`C-c d'): Opens or switches to the main live
;;     multi-lens Command Center buffer (`*LifeOS Command Center*').
;;   - `my/lifeos-views-open-groom': Opens directly to the live `[2] Groom'
;;     lens (emergent clarity HUD + ungroomed items).
;;   - `my/lifeos-views-open-specs': Opens directly to the global cross-repo
;;     GitHub Spec Kit `[5] Specs' lens.
;;   - `my/lifeos-views-open-agents': Opens directly to the `[6] Agents' lens.
;;   - `my/lifeos-views-open-tag': Prompts for ANY Supertag in your vault and
;;     opens a live sortable/filterable Notion-style table with auto-discovered
;;     Org property columns.

;;; Code:

(require 'cl-lib)
(require 'vui)
(require 'lifeos-vui-store)
(require 'lifeos-table)

(declare-function supertag-query-tags "supertag-query" ())

(defconst my/lifeos-command-center-buffer "*LifeOS Command Center*"
  "Default buffer name for the mounted LifeOS `vui.el' Command Center.")

;;;###autoload
(defun my/lifeos-command-center (&optional lens db-id view-id buffer-name)
  "Open the live-updating LifeOS `vui.el' Command Center.
Optionally select initial LENS (`now', `groom', `tasks', `projects', `specs',
`agents'), DB-ID, VIEW-ID, and BUFFER-NAME."
  (interactive)
  (let* ((buf-name (or buffer-name my/lifeos-command-center-buffer))
         (lens (or lens 'now))
         (db (or db-id
                 (pcase lens
                   ('projects 'projects)
                   ('specs 'specs)
                   ('agents 'agents)
                   (_ 'tasks))))
         (vid (or view-id
                  (pcase lens
                    ('groom 'groom)
                    ('tasks 'by-project)
                    ('projects 'active)
                    ('specs 'active)
                    ('agents 'active)
                    (_ 'actionable)))))
    (vui-mount (vui-component 'my/lifeos-command-center-root
                              :initial-lens lens
                              :initial-db db
                              :initial-view-id vid)
               buf-name)))

;;;###autoload
(defun my/lifeos-views-open-groom ()
  "Open the live `Groom & Clarify' lens (emergent clarity feedback + table)."
  (interactive)
  (my/lifeos-command-center 'groom 'tasks 'groom "*LifeOS Groom & Clarify*"))

;;;###autoload
(defun my/lifeos-views-open-specs ()
  "Open the global cross-repo GitHub Spec Kit `[5] Specs' lens."
  (interactive)
  (my/lifeos-command-center 'specs 'specs 'active))

;;;###autoload
(defun my/lifeos-views-open-agents ()
  "Open the live `[6] Agents & Delegations' lens."
  (interactive)
  (my/lifeos-command-center 'agents 'agents 'active))

;;;###autoload
(defun my/lifeos-views-open-tag (&optional tag-name)
  "Open a live Notion-style structured table for any Supertag TAG-NAME."
  (interactive)
  (let* ((known (when (fboundp 'supertag-query-tags)
                  (ignore-errors
                    (mapcar (lambda (entry)
                              (or (and (listp entry) (plist-get entry :name))
                                  (format "%s" entry)))
                            (supertag-query-tags)))))
         (tag (or tag-name
                  (completing-read "Open Supertag database (#tag): "
                                   (delete-dups (append '("task" "project" "habit" "course" "week") known))
                                   nil nil))))
    (my/lifeos-command-center 'tag (cons 'tag tag) 'all (format "*LifeOS #%s*" tag))))

(provide 'lifeos-views)
;;; org/lifeos-views.el ends here
