;; -*- lexical-binding: t -*-
;;; org/lifeos-table.el --- Notion-style live vui.el structured tables + 2D Embark

;;; Commentary:
;; Declarative, live-updating Notion-style database table component built on
;; `d12frosted/vui.el'.
;;
;; Key ergonomic principles:
;; 1. Embark-First Muscle-Memory Parity: every cell/row action uses the EXACT
;;    same key letter in `my/lifeos-table-embark-cell-map' (`C-.') and in the
;;    direct table buffer minor mode (`my/lifeos-table-nav-mode-map'), so you
;;    only need to remember `C-.' on Day 1 and naturally learn direct shortcuts.
;; 2. Sub-20ms Rendering: toolbar controls (tabs, brain-dump bar, search field,
;;    filter chips, action buttons) use native `vui' widgets while data cells
;;    use lightweight text-propertized `vui-text' nodes (zero `widget.el' lag).
;; 3. Responsive Widths (21:9 PC vs 15" MacBook): hides lower-priority columns
;;    automatically on narrow windows instead of shrinking readable fonts.

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'seq)
(require 'subr-x)
(require 'transient)
(require 'vui)
(require 'lifeos-vui-store)
(require 'lifeos-vui-canvas)
(require 'lifeos-vui-hud)
(require 'lifeos-speckit)
(require 'lifeos-delegate)

(declare-function my/lifeos-replan-from-now "lifeos-replan" ())
(declare-function my/lifeos-solver-show-portfolio-review "lifeos-solver" ())
(declare-function my/lifeos-refresh-project-analysis "lifeos-planning" ())
(declare-function my/lifeos-explain-at-point "lifeos-planning" ())
(declare-function org-timegrid-week "org-timegrid" ())

(defvar embark-keymap-alist)
(defvar embark-target-finders)
(defvar embark-general-map)

;;; Responsive Column Selection

(defcustom my/lifeos-table-page-size 60
  "Initial maximum rows rendered before offering `[Load more]' pagination."
  :type 'integer
  :group 'my/lifeos)

(defcustom my/lifeos-table-effort-presets
  '("0:15" "0:30" "0:45" "1:00" "1:30" "2:00" "3:00" "4:00")
  "Quick-pick effort presets offered during low-friction grooming."
  :type '(repeat string)
  :group 'my/lifeos)

(defun my/lifeos-table--column-budget-width (col)
  "Estimate rendered character width of COL including ` │ ' table border padding."
  (+ 3 (max (string-width (or (plist-get col :label) ""))
            (or (plist-get col :min-width)
                (plist-get col :width)
                8))))

(defun my/lifeos-table-visible-columns (columns available-width &optional hidden-ids)
  "Select responsive subset of COLUMNS that genuinely fits AVAILABLE-WIDTH.
Respects user HIDDEN-IDS, adds columns in `:priority' order while staying inside
the exact character budget (including Unicode table borders), and preserves the
original left-to-right column order.  Never shrinks font size."
  (let* ((candidates (seq-filter
                      (lambda (c) (not (memq (plist-get c :id) hidden-ids)))
                      columns))
         (budget (max 36 (- (or available-width 80) 2)))
         (by-prio (sort (copy-sequence candidates)
                        (lambda (a b)
                          (< (or (plist-get a :priority) 2)
                             (or (plist-get b :priority) 2)))))
         (chosen-ids nil)
         (used 1))
    (dolist (col by-prio)
      (let ((cw (my/lifeos-table--column-budget-width col)))
        (when (or (null chosen-ids)
                  (<= (+ used cw) budget))
          (push (plist-get col :id) chosen-ids)
          (setq used (+ used cw)))))
    (seq-filter (lambda (c) (memq (plist-get c :id) chosen-ids)) candidates)))

;;; Cell Formatting (with inline badges, relative dates & progress bars)

(defun my/lifeos-table--format-cell-text (row col-spec)
  "Format cell text and face for ROW and COL-SPEC.
Returns `(TEXT . FACE)'."
  (let* ((col-id (plist-get col-spec :id))
         (type (plist-get col-spec :type))
         (val (my/lifeos-vui-row-value row col-id))
         (max-w (or (plist-get col-spec :max-width)
                    (plist-get col-spec :width)
                    28)))
    (cond
     ((eq type :progress)
      (let* ((done (or (and (listp val) (plist-get val :done)) 0))
             (total (or (and (listp val) (plist-get val :total)) 0))
             (pct (or (and (listp val) (plist-get val :pct)) 0))
             (ratio (if (> total 0) (/ (float done) total) 0.0))
             (fill (cond ((>= pct 100) "#98C379")
                         ((>= pct 50) "#61AFEF")
                         (t "#E5C07B")))
             (bar (my/lifeos-visual-progress-bar
                   (intern (format "cell-prog-%s" (or (plist-get row :id) "x")))
                   ratio 54 10 fill "#2C313A" 6)))
        (cons (format "%s %d/%d" bar done total)
              (if (>= pct 100) 'my/lifeos-vui-good 'default))))
     ((eq type :duration)
      (let ((mins (my/lifeos-vui-parse-duration val)))
        (if mins
            (cons (my/lifeos-vui-format-duration mins) 'default)
          (cons "—" 'my/lifeos-vui-muted))))
     ((eq type :date)
      (let ((iso (my/lifeos-vui-normalize-date val)))
        (if (not iso)
            (cons "—" 'my/lifeos-vui-muted)
          (let* ((days (my/lifeos-vui-days-until iso))
                 (label (cond
                         ((null days) iso)
                         ((< days 0) (format "%s (%dd)" iso days))
                         ((= days 0) "Today")
                         ((= days 1) "Tomorrow")
                         ((<= days 7) (format "%s (+%dd)" (substring iso 5) days))
                         (t iso)))
                 (face (cond
                        ((and days (< days 0)) 'my/lifeos-vui-error)
                        ((and days (<= days 2)) 'my/lifeos-vui-warning)
                        (t 'default))))
            (cons label face)))))
     ((eq type :multi-select)
      (if (my/lifeos-vui--empty-p val)
          (cons "" 'my/lifeos-vui-muted)
        (cons (truncate-string-to-width
               (mapconcat (lambda (x) (format "#%s" x))
                          (if (listp val) val (list val)) " ")
               max-w nil nil "…")
              'my/lifeos-vui-muted)))
     ((eq type :badge)
      (let* ((s (if (my/lifeos-vui--empty-p val) "—" (format "%s" val)))
             (up (upcase s))
             (face (cond
                    ((string-match-p "READY\\|FITS\\|DETAILED\\|CONVERGED\\|DONE\\|APPROVED" up)
                     'my/lifeos-vui-good)
                    ((string-match-p "GROOM\\|COARSE\\|TIGHT\\|AT RISK\\|NEEDS YOU\\|RUNNING\\|IMPLEMENT\\|NO EFFORT" up)
                     'my/lifeos-vui-warning)
                    ((string-match-p "BLOCKED\\|INCOMPLETE\\|INFEASIBLE\\|DOES NOT FIT\\|ERROR\\|LIMIT" up)
                     'my/lifeos-vui-error)
                    (t 'my/lifeos-vui-muted))))
        (cons (truncate-string-to-width s max-w nil nil "…") face)))
     ((eq col-id 'todo)
      (let* ((s (if (my/lifeos-vui--empty-p val) "—" (format "%s" val)))
             (face (pcase (upcase s)
                     ("NEXT" 'my/lifeos-vui-good)
                     ("TODO" 'org-todo)
                     ("WAITING" 'my/lifeos-vui-warning)
                     ("DONE" 'org-done)
                     (_ 'my/lifeos-vui-muted))))
        (cons s face)))
     (t
      (let ((s (if (my/lifeos-vui--empty-p val) "—" (format "%s" val))))
        (cons (truncate-string-to-width s max-w nil nil "…")
              (if (string-equal s "—") 'my/lifeos-vui-muted 'default)))))))

;;; Cell Inspection at Point (for Direct Keys + 2D Embark)

(defun my/lifeos-table-cell-at-point ()
  "Return the `lifeos-cell' plist at point, or scan current line for first cell."
  (or (get-text-property (point) 'lifeos-cell)
      (let ((bol (line-beginning-position))
            (eol (line-end-position)))
        (let ((pos (text-property-not-all bol eol 'lifeos-cell nil)))
          (when pos (get-text-property pos 'lifeos-cell))))))

(defun my/lifeos-table--instance ()
  "Return active `vui' root instance in current buffer, or signal."
  (or (vui-get-instance)
      (user-error "Not in a mounted LifeOS VUI Command Center buffer")))

(defun my/lifeos-table--state (key)
  "Read state KEY from active `vui' root instance."
  (plist-get (vui-instance-state (my/lifeos-table--instance)) key))

;;; Interactive Cell/Row Commands (Shared 1:1 Between Direct Keys & Embark!)

(defun my/lifeos-table-read-value-for-column (col-spec current)
  "Prompt user for a typed value matching COL-SPEC starting from CURRENT."
  (let ((col-id (plist-get col-spec :id))
        (type (plist-get col-spec :type))
        (label (plist-get col-spec :label))
        (choices (plist-get col-spec :choices)))
    (cond
     ((eq type :date)
      (let ((choice (completing-read (format "%s (date / pick / clear): " label)
                                     '("Pick date (calendar)" "Today" "Tomorrow" "+3d" "+7d" "Clear")
                                     nil nil nil nil "Pick date (calendar)")))
        (cond
         ((string-equal choice "Clear") nil)
         ((string-equal choice "Today") (format-time-string "%Y-%m-%d"))
         ((string-equal choice "Tomorrow") (format-time-string "%Y-%m-%d" (time-add (current-time) (days-to-time 1))))
         ((string-equal choice "+3d") (format-time-string "%Y-%m-%d" (time-add (current-time) (days-to-time 3))))
         ((string-equal choice "+7d") (format-time-string "%Y-%m-%d" (time-add (current-time) (days-to-time 7))))
         ((my/lifeos-vui-normalize-date choice) (my/lifeos-vui-normalize-date choice))
         (t (org-read-date nil nil nil (format "%s: " label))))))
     ((eq type :duration)
      (let ((pick (completing-read
                   (format "%s (H:MM, e.g. 1:00 or clear): " label)
                   (append my/lifeos-table-effort-presets '("Clear"))
                   nil nil (when current (my/lifeos-vui-format-duration (my/lifeos-vui-parse-duration current))))))
        (if (or (string-empty-p pick) (string-equal pick "Clear")) nil pick)))
     ((and (eq type :enum) choices)
      (let ((pick (completing-read (format "%s: " label)
                                   (append choices '("Clear"))
                                   nil t nil nil (and current (format "%s" current)))))
        (if (string-equal pick "Clear") nil pick)))
     ((eq col-id 'title)
      (read-string (format "%s: " label) (and current (format "%s" current))))
     (t
      (let ((txt (read-string (format "%s (empty = clear): " label)
                              (and current (format "%s" current)))))
        (if (string-blank-p txt) nil txt))))))

(defun my/lifeos-table-edit-cell (&optional cell)
  "Edit the focused CELL (or perform primary action for Spec/Agent rows)."
  (interactive)
  (let* ((cell (or cell (my/lifeos-table-cell-at-point)))
         (row (plist-get cell :row))
         (col (plist-get cell :col)))
    (unless cell (user-error "No table cell at point"))
    (pcase (plist-get row :kind)
      ('agent (my/lifeos-delegate-open-workspace row))
      ('spec (my/lifeos-speckit-open-doc row 'tasks))
      (_
       (unless (plist-get col :editable)
         (user-error "Column `%s' is computed (try `o' to open source or `C-.' for row actions)"
                     (plist-get col :label)))
       (let ((new-val (my/lifeos-table-read-value-for-column col (plist-get cell :value))))
         (my/lifeos-vui-store-set-field row col new-val)
         (message "Updated %s -> %s" (plist-get col :label) (or new-val "(cleared)")))))))

(defun my/lifeos-table--edit-row-col (col-id &optional cell)
  "Prompt and edit column COL-ID on CELL's row."
  (let* ((cell (or cell (my/lifeos-table-cell-at-point)))
         (row (plist-get cell :row))
         (db (plist-get cell :db))
         (cols (my/lifeos-vui-database-columns db (list row)))
         (col (seq-find (lambda (c) (eq (plist-get c :id) col-id)) cols)))
    (unless (and row col)
      (user-error "Column `%s' not available on this row" col-id))
    (let ((new-val (my/lifeos-table-read-value-for-column col (my/lifeos-vui-row-value row col-id))))
      (my/lifeos-vui-store-set-field row col new-val))))

(defun my/lifeos-table-set-todo ()
  "Set TODO state for the row at point."
  (interactive)
  (my/lifeos-table--edit-row-col 'todo))

(defun my/lifeos-table-set-deadline ()
  "Set DEADLINE for the row at point."
  (interactive)
  (my/lifeos-table--edit-row-col 'deadline))

(defun my/lifeos-table-set-effort ()
  "Set EFFORT / PROJECT_EFFORT for the row at point."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (row (plist-get cell :row)))
    (if (eq (plist-get row :kind) 'project)
        (my/lifeos-table--edit-row-col 'project_effort cell)
      (my/lifeos-table--edit-row-col 'effort cell))))

(defun my/lifeos-table-set-mode ()
  "Set WORK_MODE / DEFAULT_WORK_MODE for the row at point."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (row (plist-get cell :row)))
    (if (eq (plist-get row :kind) 'project)
        (my/lifeos-table--edit-row-col 'default_work_mode cell)
      (my/lifeos-table--edit-row-col 'work_mode cell))))

(defun my/lifeos-table-set-impact ()
  "Set IMPACT for the row at point."
  (interactive)
  (my/lifeos-table--edit-row-col 'impact))

(defun my/lifeos-table-set-priority ()
  "Set Org PRIORITY (`A'-`D') for the row at point."
  (interactive)
  (my/lifeos-table--edit-row-col 'priority))

(defun my/lifeos-table-clear-cell ()
  "Clear the property of the focused cell."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (row (plist-get cell :row))
         (col (plist-get cell :col)))
    (unless (and cell (plist-get col :editable))
      (user-error "Cell at point is not clearable"))
    (my/lifeos-vui-store-set-field row col nil)
    (message "Cleared %s" (plist-get col :label))))

(defun my/lifeos-table-open-source ()
  "Jump to the authoritative Org heading, Spec Kit doc, or Agent workspace."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (row (plist-get cell :row)))
    (unless row (user-error "No row at point"))
    (pcase (plist-get row :kind)
      ('agent (my/lifeos-delegate-open-workspace row))
      ('spec (my/lifeos-speckit-open-doc row 'tasks))
      (_
       (let ((marker (plist-get row :marker))
             (file (plist-get row :file))
             (id (plist-get row :id)))
         (cond
          ((and (markerp marker) (buffer-live-p (marker-buffer marker)))
           (pop-to-buffer (marker-buffer marker))
           (goto-char marker)
           (org-reveal))
          ((and file (file-exists-p file))
           (find-file-other-window file)
           (when (and id (re-search-forward (concat ":ID:[ \t]+" (regexp-quote id)) nil t))
             (org-back-to-heading t)
             (org-reveal)))
          (t (user-error "No source location for row"))))))))

(defun my/lifeos-table-delegate-row ()
  "Launch the flexible Agent Delegation & Spec Kit Cockpit for the row at point."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (row (plist-get cell :row)))
    (unless row (user-error "No row at point"))
    (my/lifeos-delegate-open-cockpit row)))

(defun my/lifeos-table-filter-equals ()
  "Add a filter requiring the focused column to equal the cell's value."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (col-id (plist-get (plist-get cell :col) :id))
         (val (plist-get cell :value))
         (inst (my/lifeos-table--instance)))
    (unless cell (user-error "No cell at point"))
    (let ((flt (if (my/lifeos-vui--empty-p val)
                   (list :col col-id :op 'empty)
                 (list :col col-id :op 'eq :val val))))
      (vui-set-state :filters (lambda (old) (append old (list flt))) inst))))

(defun my/lifeos-table-filter-exclude ()
  "Add a filter excluding rows matching the focused cell's value."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (col-id (plist-get (plist-get cell :col) :id))
         (val (plist-get cell :value))
         (inst (my/lifeos-table--instance)))
    (unless cell (user-error "No cell at point"))
    (let ((flt (if (my/lifeos-vui--empty-p val)
                   (list :col col-id :op 'not-empty)
                 (list :col col-id :op 'neq :val val))))
      (vui-set-state :filters (lambda (old) (append old (list flt))) inst))))

(defun my/lifeos-table-toggle-sort-column (&optional col-id-override)
  "Cycle sort on focused column (or COL-ID-OVERRIDE): asc -> desc -> off."
  (interactive)
  (let* ((cell (unless col-id-override (my/lifeos-table-cell-at-point)))
         (col-id (or col-id-override (plist-get (plist-get cell :col) :id)))
         (inst (my/lifeos-table--instance)))
    (unless col-id (user-error "No column at point"))
    (vui-set-state
     :sorts
     (lambda (old)
       (let ((existing (seq-find (lambda (s) (eq (plist-get s :col) col-id)) old))
             (others (seq-remove (lambda (s) (eq (plist-get s :col) col-id)) old)))
         (cond
          ((null existing) (cons (list :col col-id :dir :asc) others))
          ((eq (plist-get existing :dir) :asc) (cons (list :col col-id :dir :desc) others))
          (t others))))
     inst)))

(defun my/lifeos-table-toggle-group-column (&optional col-id-override)
  "Toggle grouping by focused column (or COL-ID-OVERRIDE)."
  (interactive)
  (let* ((cell (unless col-id-override (my/lifeos-table-cell-at-point)))
         (col-id (or col-id-override (plist-get (plist-get cell :col) :id)))
         (inst (my/lifeos-table--instance)))
    (unless col-id (user-error "No column at point"))
    (vui-set-state :group-by (lambda (old) (if (eq old col-id) nil col-id)) inst)))

;;; Buffer-Level View Controls, Brain-Dump & `transient` Menus

(defun my/lifeos-table-add-filter-interactive ()
  "Interactively build and append a typed filter rule."
  (interactive)
  (let* ((inst (my/lifeos-table--instance))
         (db (my/lifeos-table--state :db-id))
         (cols (my/lifeos-vui-database-columns db (my/lifeos-vui-store-rows db)))
         (col-names (mapcar (lambda (c) (cons (plist-get c :label) (plist-get c :id))) cols))
         (col-pick (completing-read "Filter column: " (mapcar #'car col-names) nil t))
         (col-id (cdr (assoc col-pick col-names)))
         (op-str (completing-read "Operator: "
                                  '("eq" "neq" "contains" "empty" "not-empty" "within-days" "needs-grooming" "is-active" "unblocked")
                                  nil t))
         (op (intern op-str))
         (val (unless (memq op '(empty not-empty needs-grooming is-active unblocked))
                (read-string (format "Value for %s %s: " col-pick op-str)))))
    (vui-set-state :filters
                   (lambda (old)
                     (append old (list (if val (list :col col-id :op op :val val)
                                         (list :col col-id :op op)))))
                   inst)))

(defun my/lifeos-table-clear-filters ()
  "Clear all active filters and search query in the current table."
  (interactive)
  (let ((inst (my/lifeos-table--instance)))
    (vui-set-state :filters nil inst)
    (vui-set-state :search-query "" inst)))

(defun my/lifeos-table-set-group-interactive ()
  "Choose a grouping column (or `None' / `deadline-bucket')."
  (interactive)
  (let* ((inst (my/lifeos-table--instance))
         (db (my/lifeos-table--state :db-id))
         (cols (my/lifeos-vui-database-columns db (my/lifeos-vui-store-rows db)))
         (choices (append '(("None" . nil) ("Deadline Bucket" . deadline-bucket))
                          (mapcar (lambda (c) (cons (plist-get c :label) (plist-get c :id))) cols)))
         (pick (completing-read "Group by: " (mapcar #'car choices) nil t)))
    (vui-set-state :group-by (cdr (assoc pick choices)) inst)))

(defun my/lifeos-table-save-current-view ()
  "Persist the current filters, sorts, grouping, and hidden columns to `views.eld'."
  (interactive)
  (let* ((inst (my/lifeos-table--instance))
         (db (my/lifeos-table--state :db-id))
         (label (read-string "Save view as: "))
         (vid (intern (my/lifeos-delegate-slugify label)))
         (view (list :id vid
                     :label label
                     :filters (my/lifeos-table--state :filters)
                     :sorts (my/lifeos-table--state :sorts)
                     :group-by (my/lifeos-table--state :group-by)
                     :hidden-cols (my/lifeos-table--state :hidden-cols))))
    (my/lifeos-vui-save-view db view)
    (vui-set-state :active-view-id vid inst)
    (vui-set-state :store-rev #'1+ inst)
    (message "Saved view `%s' to %s" label (my/lifeos-vui--views-file-path))))

(defun my/lifeos-table-toggle-column-visibility ()
  "Toggle visibility of a column in the current database view."
  (interactive)
  (let* ((inst (my/lifeos-table--instance))
         (db (my/lifeos-table--state :db-id))
         (cols (my/lifeos-vui-database-columns db (my/lifeos-vui-store-rows db)))
         (hidden (my/lifeos-table--state :hidden-cols))
         (choices (mapcar (lambda (c)
                            (let ((id (plist-get c :id)))
                              (cons (format "%s %s"
                                            (if (memq id hidden) "[ ]" "[x]")
                                            (plist-get c :label))
                                    id)))
                          cols))
         (pick (completing-read "Toggle column: " (mapcar #'car choices) nil t))
         (cid (cdr (assoc pick choices))))
    (vui-set-state :hidden-cols
                   (lambda (old) (if (memq cid old) (remq cid old) (cons cid old)))
                   inst)))

(defun my/lifeos-table-quick-add-here (&optional text-override)
  "Capture a new item into the active database pre-filling equality filters."
  (interactive)
  (let* ((inst (my/lifeos-table--instance))
         (db (my/lifeos-table--state :db-id))
         (filters (my/lifeos-table--state :filters))
         (text (or text-override (read-string (format "New %s item: " db))))
         (initial-props
          (delq nil
                (mapcar (lambda (flt)
                          (when (eq (plist-get flt :op) 'eq)
                            (cons (upcase (symbol-name (plist-get flt :col)))
                                  (plist-get flt :val))))
                        filters))))
    (my/lifeos-vui-store-quick-dump text (if (memq db '(specs agents)) 'tasks db) initial-props)
    (vui-set-state :store-rev #'1+ inst)
    (message "Added `%s'" text)))

(defun my/lifeos-table-force-refresh ()
  "Refresh LifeOS analysis, Spec Kit scan, and re-render the active VUI table."
  (interactive)
  (when (fboundp 'my/lifeos-refresh-project-analysis)
    (ignore-errors (my/lifeos-refresh-project-analysis)))
  (when (fboundp 'my/lifeos-speckit-discover-features)
    (ignore-errors (my/lifeos-speckit-discover-features)))
  (vui-set-state :store-rev #'1+ (my/lifeos-table--instance))
  (message "LifeOS Command Center refreshed."))

(defun my/lifeos-table-next-row ()
  "Move point to the next data row in the LifeOS table."
  (interactive)
  (forward-line 1)
  (while (and (not (eobp)) (null (my/lifeos-table-cell-at-point)))
    (forward-line 1))
  (when-let* ((pos (text-property-not-all (line-beginning-position) (line-end-position) 'lifeos-cell nil)))
    (goto-char pos)))

(defun my/lifeos-table-prev-row ()
  "Move point to the previous data row in the LifeOS table."
  (interactive)
  (forward-line -1)
  (while (and (not (bobp)) (null (my/lifeos-table-cell-at-point)))
    (forward-line -1))
  (when-let* ((pos (text-property-not-all (line-beginning-position) (line-end-position) 'lifeos-cell nil)))
    (goto-char pos)))

(defun my/lifeos-table-next-cell ()
  "Move point to the next cell on the current line or next row."
  (interactive)
  (let* ((cur (get-text-property (point) 'lifeos-cell))
         (next (next-single-property-change (point) 'lifeos-cell)))
    (while (and next (< next (point-max))
                (or (null (get-text-property next 'lifeos-cell))
                    (eq (get-text-property next 'lifeos-cell) cur)))
      (setq next (next-single-property-change next 'lifeos-cell)))
    (if (and next (get-text-property next 'lifeos-cell))
        (goto-char next)
      (vui-forward))))

(defun my/lifeos-table-prev-cell ()
  "Move point to the previous cell."
  (interactive)
  (let* ((cur (get-text-property (point) 'lifeos-cell))
         (prev (previous-single-property-change (point) 'lifeos-cell)))
    (while (and prev (> prev (point-min))
                (or (null (get-text-property (1- prev) 'lifeos-cell))
                    (eq (get-text-property (1- prev) 'lifeos-cell) cur)))
      (setq prev (previous-single-property-change prev 'lifeos-cell)))
    (if (and prev (> prev (point-min)) (get-text-property (1- prev) 'lifeos-cell))
        (goto-char (or (previous-single-property-change prev 'lifeos-cell) (point-min)))
      (vui-backward))))

;;; `transient` View & Planning Actions Menu (`P`)

(transient-define-prefix my/lifeos-table-actions-transient ()
  "Zero-memorization LifeOS View, Filter, Sort & Planning Actions."
  [["Filter & Organize"
    ("f" "Add filter" my/lifeos-table-add-filter-interactive)
    ("F" "Clear all filters" my/lifeos-table-clear-filters)
    ("s" "Sort by current column" my/lifeos-table-toggle-sort-column)
    ("g" "Group by..." my/lifeos-table-set-group-interactive)
    ("v" "Toggle columns" my/lifeos-table-toggle-column-visibility)
    ("S" "Save view to views.eld" my/lifeos-table-save-current-view)]
   ["Planning & Visuals"
    ("p" "Replan from now" my/lifeos-replan-from-now)
    ("R" "Portfolio review" my/lifeos-solver-show-portfolio-review)
    ("G" "Open Gantt chart (eas.el)" my/lifeos-hud-open-gantt-chart)
    ("w" "Toggle week timegrid" org-timegrid-week)
    ("r" "Force refresh" my/lifeos-table-force-refresh)]
   ["Capture & Delegate"
    ("a" "Add row to current view" my/lifeos-table-quick-add-here)
    ("D" "Delegate row to agent" my/lifeos-table-delegate-row)
    ("M" "Log meal (self-care)" my/lifeos-hud-log-meal)
    ("B" "Log break (self-care)" my/lifeos-hud-log-break)
    ("q" "Close menu" transient-quit-one)]])

;;; Embark-First 2D Cell Keymap + Identical Direct Table Minor Mode Keymap

(defvar-keymap my/lifeos-table-embark-cell-map
  :doc "2D cell-aware Embark action map (`C-.') — identical keys to direct table shortcuts."
  "RET" #'my/lifeos-table-edit-cell
  "e" #'my/lifeos-table-edit-cell
  "t" #'my/lifeos-table-set-todo
  "d" #'my/lifeos-table-set-deadline
  "E" #'my/lifeos-table-set-effort
  "m" #'my/lifeos-table-set-mode
  "i" #'my/lifeos-table-set-impact
  "p" #'my/lifeos-table-set-priority
  "x" #'my/lifeos-table-clear-cell
  "=" #'my/lifeos-table-filter-equals
  "!" #'my/lifeos-table-filter-exclude
  "s" #'my/lifeos-table-toggle-sort-column
  "g" #'my/lifeos-table-toggle-group-column
  "D" #'my/lifeos-table-delegate-row
  "K" #'my/lifeos-table-open-spec-doc
  "o" #'my/lifeos-table-open-source)

(defun my/lifeos-table--embark-cell-target ()
  "Return a 2D `lifeos-cell' Embark target at point when inside a LifeOS table."
  (when-let* ((cell (get-text-property (point) 'lifeos-cell)))
    (let* ((start (or (previous-single-property-change (1+ (point)) 'lifeos-cell) (point)))
           (end (or (next-single-property-change (point) 'lifeos-cell) (line-end-position)))
           (col-label (plist-get (plist-get cell :col) :label))
           (title (or (plist-get (plist-get cell :row) :title)
                      (plist-get (plist-get cell :row) :feature)
                      (plist-get (plist-get cell :row) :task)
                      "")))
      `(lifeos-cell ,(format "%s [%s]" title col-label) ,start . ,end))))

(with-eval-after-load 'embark
  (set-keymap-parent my/lifeos-table-embark-cell-map embark-general-map)
  (add-to-list 'embark-keymap-alist '(lifeos-cell my/lifeos-table-embark-cell-map))
  (add-to-list 'embark-target-finders #'my/lifeos-table--embark-cell-target))

(defun my/lifeos-table-switch-lens (new-lens new-db new-vid)
  "Switch active Command Center buffer to NEW-LENS / NEW-DB / NEW-VID."
  (let* ((inst (my/lifeos-table--instance))
         (vs (my/lifeos-vui-views-for-db new-db))
         (v (or (seq-find (lambda (x) (equal (plist-get x :id) new-vid)) vs) (car vs))))
    (vui-set-state :lens new-lens inst)
    (vui-set-state :db-id new-db inst)
    (vui-set-state :active-view-id (plist-get v :id) inst)
    (vui-set-state :filters (plist-get v :filters) inst)
    (vui-set-state :sorts (plist-get v :sorts) inst)
    (vui-set-state :group-by (plist-get v :group-by) inst)
    (vui-set-state :hidden-cols (plist-get v :hidden-cols) inst)
    (vui-set-state :initialized-view t inst)))

(defun my/lifeos-table-open-spec-doc ()
  "Open `spec.md', `plan.md', or `tasks.md' for the Spec Kit row at point."
  (interactive)
  (let* ((cell (my/lifeos-table-cell-at-point))
         (row (plist-get cell :row)))
    (unless (eq (plist-get row :kind) 'spec)
      (user-error "Not on a Spec Kit feature row"))
    (let ((which (intern (completing-read "Open Spec Kit doc: " '("tasks" "spec" "plan") nil t))))
      (my/lifeos-speckit-open-doc row which))))

(defvar-keymap my/lifeos-table-nav-mode-map
  :doc "Direct keyboard shortcuts in LifeOS VUI table buffers (1:1 parity with Embark)."
  "1" (lambda () (interactive) (my/lifeos-table-switch-lens 'now 'tasks 'actionable))
  "2" (lambda () (interactive) (my/lifeos-table-switch-lens 'groom 'tasks 'groom))
  "3" (lambda () (interactive) (my/lifeos-table-switch-lens 'tasks 'tasks 'by-project))
  "4" (lambda () (interactive) (my/lifeos-table-switch-lens 'projects 'projects 'active))
  "5" (lambda () (interactive) (my/lifeos-table-switch-lens 'specs 'specs 'active))
  "6" (lambda () (interactive) (my/lifeos-table-switch-lens 'agents 'agents 'active))
  "n" #'my/lifeos-table-next-row
  "p" #'my/lifeos-table-prev-row
  "TAB" #'my/lifeos-table-next-cell
  "<backtab>" #'my/lifeos-table-prev-cell
  "RET" #'my/lifeos-table-edit-cell
  "e" #'my/lifeos-table-edit-cell
  "t" #'my/lifeos-table-set-todo
  "d" #'my/lifeos-table-set-deadline
  "E" #'my/lifeos-table-set-effort
  "m" #'my/lifeos-table-set-mode
  "i" #'my/lifeos-table-set-impact
  "x" #'my/lifeos-table-clear-cell
  "=" #'my/lifeos-table-filter-equals
  "!" #'my/lifeos-table-filter-exclude
  "s" #'my/lifeos-table-toggle-sort-column
  "g" #'my/lifeos-table-toggle-group-column
  "D" #'my/lifeos-table-delegate-row
  "K" #'my/lifeos-table-open-spec-doc
  "o" #'my/lifeos-table-open-source
  "f" #'my/lifeos-table-add-filter-interactive
  "F" #'my/lifeos-table-clear-filters
  "G" #'my/lifeos-hud-open-gantt-chart
  "v" #'my/lifeos-table-toggle-column-visibility
  "S" #'my/lifeos-table-save-current-view
  "P" #'my/lifeos-table-actions-transient
  "a" #'my/lifeos-table-quick-add-here
  "+" #'my/lifeos-table-quick-add-here
  "r" #'my/lifeos-table-force-refresh
  "w" #'org-timegrid-week
  "q" #'quit-window)

(define-minor-mode my/lifeos-table-nav-mode
  "Keyboard navigation & Embark-parity editing mode for LifeOS VUI tables."
  :lighter " LifeTbl"
  :keymap my/lifeos-table-nav-mode-map)

;;; Declarative `vui.el` Command Center Root Component

(defun my/lifeos-table--format-filter-chip (flt)
  "Render human-readable text for filter plist FLT."
  (let ((col (plist-get flt :col))
        (op (plist-get flt :op))
        (val (plist-get flt :val)))
    (pcase op
      ('is-active "Active")
      ('unblocked "Unblocked")
      ('needs-grooming "Needs Grooming")
      ('empty (format "%s is empty" col))
      ('not-empty (format "%s set" col))
      ('eq (format "%s = %s" col val))
      ('neq (format "%s ≠ %s" col val))
      (_ (format "%s %s %s" col op (or val ""))))))

(defun my/lifeos-table--build-cell-vnode (row col-spec db-id &optional width-cap)
  "Build lightweight propertized `vui-text' cell carrying 2D Embark + Org marker."
  (let* ((effective-col (if (and width-cap
                                 (memq (plist-get col-spec :id) '(title feature task project next_task)))
                            (plist-put (copy-sequence col-spec) :max-width
                                       (min width-cap (or (plist-get col-spec :max-width) width-cap)))
                          col-spec))
         (formatted (my/lifeos-table--format-cell-text row effective-col))
         (text (car formatted))
         (face (cdr formatted))
         (marker (plist-get row :marker))
         (cell-meta (list :row row
                          :col col-spec
                          :value (my/lifeos-vui-row-value row (plist-get col-spec :id))
                          :db db-id))
         (help (format "C-. Embark | RET edit %s | = filter | s sort | D delegate"
                       (plist-get col-spec :label))))
    (apply #'vui-text
           text
           :face face
           :help-echo help
           'lifeos-cell cell-meta
           (when (and (markerp marker) (buffer-live-p (marker-buffer marker)))
             (list 'org-marker marker 'org-hd-marker marker)))))

(defun my/lifeos-table--install-buffer-keymap ()
  "Install LifeOS table shortcuts into the buffer's local major-mode keymap.
Using the local map (rather than a minor mode) guarantees that `vui-field'
text-property `widget-field-keymap' ALWAYS takes precedence when typing inside
Dump or Search inputs, while single-key shortcuts work everywhere else."
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map (or (current-local-map) (make-sparse-keymap)))
    (map-keymap
     (lambda (ev def)
       (define-key map (vector ev) def))
     my/lifeos-table-nav-mode-map)
    (use-local-map map)))

(defun my/lifeos-table--render-group-table (group visible-cols db-id sorts page-limit &optional win-w)
  "Render one `vui-table' vnode for GROUP fitting cleanly inside WIN-W."
  (let* ((rows (seq-take (plist-get group :rows) page-limit))
         (narrow-cap (when (and win-w (< win-w 110))
                       (max 18 (- win-w 56))))
         (vui-cols
          (mapcar (lambda (c)
                    (let* ((cid (plist-get c :id))
                           (sort-entry (seq-find (lambda (s) (eq (plist-get s :col) cid)) sorts))
                           (arrow (cond ((null sort-entry) "")
                                        ((eq (plist-get sort-entry :dir) :asc) " ↑")
                                        (t " ↓")))
                           (hdr (concat (plist-get c :label) arrow))
                           (base-min (or (plist-get c :min-width)
                                         (plist-get c :width)
                                         6))
                           (min-w (max (string-width hdr)
                                       (if (and narrow-cap (memq cid '(title feature task)))
                                           (min base-min narrow-cap)
                                         base-min))))
                      (append (list :header hdr :min-width min-w)
                              (when (plist-get c :align) (list :align (plist-get c :align))))))
                  visible-cols))
         (vui-rows
          (mapcar (lambda (row)
                    (mapcar (lambda (c) (my/lifeos-table--build-cell-vnode row c db-id narrow-cap))
                            visible-cols))
                  rows)))
    (vui-table
     :columns vui-cols
     :rows vui-rows
     :border :unicode
     :sticky-header nil
     :header-face 'my/lifeos-vui-header)))

(vui-defcomponent my/lifeos-command-center-root (initial-lens initial-db initial-view-id)
  "Top-level live-updating LifeOS Executive-Function Command Center."
  :state ((lens (or initial-lens 'now))
          (db-id (or initial-db 'tasks))
          (active-view-id (or initial-view-id 'actionable))
          (search-query "")
          (dump-text "")
          (filters nil)
          (sorts nil)
          (group-by nil)
          (hidden-cols nil)
          (collapsed-groups nil)
          (page-limit my/lifeos-table-page-size)
          (show-hud t)
          (win-width (max 60 (window-body-width)))
          (store-rev 0)
          (initialized-view nil))
  :render
  (progn
    ;; Subscribe reactively to Supertag + LifeOS analysis + Org clock + window resize + 30s HUD tick
    (vui-use-effect ()
      (let* ((buf (current-buffer))
             (bump (vui-with-async-context (vui-set-state :store-rev #'1+)))
             (update-width
              (vui-async-callback (new-w)
                (vui-set-state :win-width new-w)))
             (resize-timer nil)
             (last-w (max 60 (window-body-width)))
             (on-resize
              (lambda (_frame-or-win)
                (when (buffer-live-p buf)
                  (when-let* ((win (get-buffer-window buf t)))
                    (let ((w (max 60 (window-body-width win))))
                      (unless (= w last-w)
                        (setq last-w w)
                        (when (timerp resize-timer) (cancel-timer resize-timer))
                        (setq resize-timer
                              (run-with-timer
                               0.08 nil
                               (lambda (target-w)
                                 (setq resize-timer nil)
                                 (funcall update-width target-w))
                               w))))))))
             (unsub (my/lifeos-vui-subscribe bump))
             (tick-timer (run-with-timer 30 30 bump)))
        (when (fboundp 'display-line-numbers-mode)
          (display-line-numbers-mode -1))
        (setq-local truncate-lines t)
        (my/lifeos-table--install-buffer-keymap)
        (add-hook 'window-size-change-functions on-resize nil t)
        (lambda ()
          (when (timerp resize-timer) (cancel-timer resize-timer))
          (when (timerp tick-timer) (cancel-timer tick-timer))
          (remove-hook 'window-size-change-functions on-resize t)
          (when (functionp unsub) (funcall unsub)))))

    ;; Apply initial preset view once on first mount
    (let* ((views (my/lifeos-vui-views-for-db db-id))
           (active-view (or (seq-find (lambda (v) (equal (plist-get v :id) active-view-id)) views)
                            (car views)))
           (eff-filters (if initialized-view filters (plist-get active-view :filters)))
           (eff-sorts (if initialized-view sorts (plist-get active-view :sorts)))
           (eff-group (if initialized-view group-by (plist-get active-view :group-by)))
           (eff-hidden (if initialized-view hidden-cols (plist-get active-view :hidden-cols)))
           (task-rows (vui-use-memo (store-rev) (my/lifeos-vui-store-rows 'tasks)))
           (proj-rows (vui-use-memo (store-rev) (my/lifeos-vui-store-rows 'projects)))
           (raw-rows (vui-use-memo (store-rev db-id)
                       (cond ((eq db-id 'tasks) task-rows)
                             ((eq db-id 'projects) proj-rows)
                             (t (my/lifeos-vui-store-rows db-id)))))
           (all-cols (vui-use-memo (db-id raw-rows)
                       (my/lifeos-vui-database-columns db-id raw-rows)))
           (win-w (max 60 (or win-width (window-body-width))))
           (compact-p (< win-w 115))
           (visible-cols (my/lifeos-table-visible-columns all-cols win-w eff-hidden))
           (hidden-count (- (length all-cols) (length visible-cols)))
           (processed-groups
            (vui-use-memo (raw-rows eff-filters search-query eff-sorts eff-group all-cols)
              (let* ((f (my/lifeos-vui-filter-rows raw-rows eff-filters search-query))
                     (s (my/lifeos-vui-sort-rows f eff-sorts all-cols)))
                (my/lifeos-vui-group-rows s eff-group))))
           (total-matched (cl-loop for g in processed-groups sum (plist-get g :count)))
           (switch-lens
            (lambda (new-lens new-db new-vid)
              (let* ((vs (my/lifeos-vui-views-for-db new-db))
                     (v (or (seq-find (lambda (x) (equal (plist-get x :id) new-vid)) vs) (car vs))))
                (vui-set-state :lens new-lens)
                (vui-set-state :db-id new-db)
                (vui-set-state :active-view-id (plist-get v :id))
                (vui-set-state :filters (plist-get v :filters))
                (vui-set-state :sorts (plist-get v :sorts))
                (vui-set-state :group-by (plist-get v :group-by))
                (vui-set-state :hidden-cols (plist-get v :hidden-cols))
                (vui-set-state :initialized-view t))))
           (lens-bar
            (vui-hstack
             :spacing 1
             (vui-text "LifeOS" :face 'my/lifeos-vui-title)
             (vui-button "1 Now"
                         :face (if (eq lens 'now) 'my/lifeos-vui-tab-active 'my/lifeos-vui-tab-inactive)
                         :on-click (lambda () (funcall switch-lens 'now 'tasks 'actionable)))
             (vui-button "2 Groom"
                         :face (if (eq lens 'groom) 'my/lifeos-vui-tab-active 'my/lifeos-vui-tab-inactive)
                         :on-click (lambda () (funcall switch-lens 'groom 'tasks 'groom)))
             (vui-button "3 Tasks"
                         :face (if (eq lens 'tasks) 'my/lifeos-vui-tab-active 'my/lifeos-vui-tab-inactive)
                         :on-click (lambda () (funcall switch-lens 'tasks 'tasks 'by-project)))
             (vui-button "4 Projects"
                         :face (if (eq lens 'projects) 'my/lifeos-vui-tab-active 'my/lifeos-vui-tab-inactive)
                         :on-click (lambda () (funcall switch-lens 'projects 'projects 'active)))
             (vui-button "5 Specs"
                         :face (if (eq lens 'specs) 'my/lifeos-vui-tab-active 'my/lifeos-vui-tab-inactive)
                         :on-click (lambda () (funcall switch-lens 'specs 'specs 'active)))
             (vui-button "6 Agents"
                         :face (if (eq lens 'agents) 'my/lifeos-vui-tab-active 'my/lifeos-vui-tab-inactive)
                         :on-click (lambda () (funcall switch-lens 'agents 'agents 'active)))
             (vui-button (if show-hud "HUD:On" "HUD:Off")
                         :on-click (lambda () (vui-set-state :show-hud (not show-hud))))))
           (dump-row
            (vui-hstack
             :spacing 1
             (vui-text "Dump:" :face 'bold)
             (vui-field
              :key 'lifeos-dump-field
              :value dump-text
              :size (if compact-p (max 20 (- win-w 28)) 42)
              :face 'my/lifeos-vui-field
              :placeholder "Brain-dump a thought or task (RET -> inbox)..."
              :on-change (lambda (val) (vui-set-state :dump-text val))
              :on-submit (lambda (val)
                           (unless (string-blank-p val)
                             (my/lifeos-vui-store-quick-dump val nil nil)
                             (vui-set-state :dump-text "")
                             (vui-set-state :store-rev #'1+)
                             (message "Captured to inbox.org"))))
             (vui-button "+Add Here"
                         :on-click (lambda ()
                                     (if (not (string-blank-p dump-text))
                                         (progn
                                           (my/lifeos-table-quick-add-here dump-text)
                                           (vui-set-state :dump-text ""))
                                       (my/lifeos-table-quick-add-here))))))
           (search-row
            (vui-hstack
             :spacing 1
             (vui-text "Search:" :face 'bold)
             (vui-field
              :key 'lifeos-search-field
              :value search-query
              :size (if compact-p (max 16 (- win-w 24)) 22)
              :face 'my/lifeos-vui-field
              :placeholder "Filter live..."
              :on-change (lambda (val) (vui-set-state :search-query val)))))
           (dump-bar
            (if compact-p
                (vui-vstack :spacing 0 dump-row search-row)
              (vui-hstack :spacing 2 dump-row search-row)))
           (view-tabs
            (apply #'vui-hstack
                   :spacing 1
                   (append
                    (mapcar
                     (lambda (v)
                       (let ((vid (plist-get v :id)))
                         (vui-button
                          (plist-get v :label)
                          :face (if (equal vid (plist-get active-view :id))
                                    'my/lifeos-vui-tab-active
                                  'my/lifeos-vui-tab-inactive)
                          :on-click (lambda ()
                                      (vui-set-state :active-view-id vid)
                                      (vui-set-state :filters (plist-get v :filters))
                                      (vui-set-state :sorts (plist-get v :sorts))
                                      (vui-set-state :group-by (plist-get v :group-by))
                                      (vui-set-state :hidden-cols (plist-get v :hidden-cols))
                                      (vui-set-state :initialized-view t)))))
                     views)
                    (list
                     (vui-button "+Filter" :on-click #'my/lifeos-table-add-filter-interactive)
                     (vui-button "Group" :on-click #'my/lifeos-table-set-group-interactive)
                     (vui-button "Cols" :on-click #'my/lifeos-table-toggle-column-visibility)
                     (vui-button "Save View" :on-click #'my/lifeos-table-save-current-view)
                     (vui-button "Actions (P)" :on-click #'my/lifeos-table-actions-transient)))))
           (filter-bar
            (when (or eff-filters eff-group (> hidden-count 0) (not (string-empty-p search-query)))
              (apply #'vui-hstack
                     :spacing 1
                     (append
                      (list (vui-text (format "%d shown%s"
                                              total-matched
                                              (if (> hidden-count 0)
                                                  (format " (+%d cols hidden, v)" hidden-count)
                                                ""))
                                      :face 'my/lifeos-vui-muted))
                      (cl-loop for flt in eff-filters
                               for idx from 0
                               collect
                               (let ((remove-idx idx))
                                 (vui-button
                                  (concat (my/lifeos-table--format-filter-chip flt) " ×")
                                  :face 'my/lifeos-vui-chip
                                  :on-click (lambda ()
                                              (vui-set-state :initialized-view t)
                                              (vui-set-state
                                               :filters
                                               (cl-loop for x in eff-filters
                                                        for j from 0
                                                        unless (= j remove-idx) collect x))))))
                      (when eff-group
                        (list (vui-button (format "Group: %s ×" eff-group)
                                          :face 'my/lifeos-vui-chip
                                          :on-click (lambda ()
                                                      (vui-set-state :initialized-view t)
                                                      (vui-set-state :group-by nil)))))))))
           (body-nodes
            (if (= total-matched 0)
                (list (vui-text "  No matching items. Clear filters (F) or brain-dump a new item above."
                                :face 'my/lifeos-vui-muted))
              (cl-loop
               for grp in processed-groups
               for gkey = (plist-get grp :key)
               for collapsed = (and gkey (member gkey collapsed-groups))
               append
               (delq
                nil
                (list
                 (when gkey
                   (let ((toggle-key gkey))
                     (vui-button
                      (format "%s %s  (%d items%s%s)"
                              (if collapsed "▸" "▾")
                              gkey
                              (plist-get grp :count)
                              (if (> (plist-get grp :remaining-minutes) 0)
                                  (format " · %s left" (my/lifeos-vui-format-duration (plist-get grp :remaining-minutes)))
                                "")
                              (if (> (plist-get grp :ungroomed-count) 0)
                                  (format " · %d to groom" (plist-get grp :ungroomed-count))
                                ""))
                      :face 'my/lifeos-vui-group-header
                      :no-decoration t
                      :on-click (lambda ()
                                  (vui-set-state
                                   :collapsed-groups
                                   (lambda (old)
                                     (if (member toggle-key old)
                                         (remove toggle-key old)
                                       (cons toggle-key old))))))))
                 (unless collapsed
                   (my/lifeos-table--render-group-table grp visible-cols db-id eff-sorts page-limit win-w))))))))
      (apply #'vui-vstack
             :spacing 1
             (delq nil
                   (append
                    (list lens-bar
                          (when show-hud
                            (my/lifeos-hud-render-vnode
                             task-rows proj-rows compact-p
                             (my/lifeos-delegate-hud-summary)))
                          dump-bar
                          view-tabs
                          filter-bar)
                    body-nodes
                    (list (vui-text "Tip: Press C-. (Embark) on any cell to discover actions — direct keys match Embark 1:1 | P menu | D delegate | w week"
                                    :face 'my/lifeos-vui-muted))))))))

(provide 'lifeos-table)
;;; org/lifeos-table.el ends here
