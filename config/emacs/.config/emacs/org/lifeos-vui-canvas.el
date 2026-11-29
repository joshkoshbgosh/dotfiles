;; -*- lexical-binding: t -*-
;;; org/lifeos-vui-canvas.el --- Emacs 32 Canvas API + SVG fallback visual engine

;;; Commentary:
;; Provides a unified 2D visual surface abstraction for LifeOS VUI HUD widgets:
;; - On Emacs 32 GUI frames (`(image-type-available-p 'canvas)'), renders
;;   directly into a zero-copy in-memory ARGB32 `:type canvas' pixel buffer
;;   updated in place via `canvas-refresh' — zero PNG/SVG encode-decode overhead
;;   and interactive `:map' clickable hotspots.
;; - Automatically falls back to built-in `svg.el' (or crisp Unicode blocks in
;;   terminal/batch frames) so every visual works identically across GUI,
;;   terminal, and headless ERT tests.

;;; Code:

(require 'cl-lib)
(require 'svg)
(require 'subr-x)

(defcustom my/lifeos-visual-backend 'auto
  "Preferred rendering backend for LifeOS HUD visuals.
`auto' uses Emacs 32 `canvas' on GUI frames when available, else `svg',
else `text'.  Set explicitly to `canvas', `svg', or `text' to override."
  :type '(choice (const :tag "Auto (Emacs 32 Canvas -> SVG -> Text)" auto)
                 (const :tag "Emacs 32 Canvas API" canvas)
                 (const :tag "Built-in SVG" svg)
                 (const :tag "Unicode Text Only" text))
  :group 'my/lifeos)

(defvar my/lifeos-canvas--registry (make-hash-table :test #'eq)
  "Cache of persistent Emacs 32 canvas image specs keyed by symbol ID.")

(defun my/lifeos-canvas-available-p ()
  "Return non-nil when Emacs 32 Canvas images can be rendered in this frame."
  (and (display-graphic-p)
       (fboundp 'canvas-refresh)
       (fboundp 'image-type-available-p)
       (image-type-available-p 'canvas)))

(defun my/lifeos-svg-available-p ()
  "Return non-nil when SVG images can be rendered in this frame."
  (and (display-graphic-p)
       (fboundp 'image-type-available-p)
       (image-type-available-p 'svg)))

(defun my/lifeos-visual-backend-effective ()
  "Return the active visual backend symbol: `canvas', `svg', or `text'."
  (pcase my/lifeos-visual-backend
    ('canvas (if (my/lifeos-canvas-available-p) 'canvas 'svg))
    ('svg (if (my/lifeos-svg-available-p) 'svg 'text))
    ('text 'text)
    (_ (cond
        ((my/lifeos-canvas-available-p) 'canvas)
        ((my/lifeos-svg-available-p) 'svg)
        (t 'text)))))

;;; Color Conversion (`#RRGGBB' -> ARGB32 fixnum `#xFFRRGGBB')

(defun my/lifeos-canvas-hex-to-argb (hex &optional alpha)
  "Convert `#RRGGBB' string HEX and optional ALPHA (0..255) to ARGB32 fixnum."
  (let* ((clean (string-remove-prefix "#" (or hex "888888")))
         (rgb (if (= (length clean) 6)
                  (string-to-number clean 16)
                #x888888))
         (a (logand (or alpha #xFF) #xFF)))
    (logior (ash a 24) rgb)))

(defun my/lifeos-canvas-face-hex (face attr fallback)
  "Resolve FACE's ATTR (`:foreground' or `:background') to a `#RRGGBB' string."
  (let* ((raw (face-attribute face attr nil 'default))
         (rgb (and (stringp raw) (color-name-to-rgb raw))))
    (if rgb
        (format "#%02X%02X%02X"
                (round (* 255 (nth 0 rgb)))
                (round (* 255 (nth 1 rgb)))
                (round (* 255 (nth 2 rgb))))
      fallback)))

;;; Pure-Elisp ARGB32 Canvas Surface & Primitives (Emacs 32)

(defun my/lifeos-canvas-acquire (id width height bg-hex &optional image-map)
  "Acquire or resize a reusable Emacs 32 `:type canvas' image keyed by ID.
Returns a plist `(:image IMG :buffer VEC :width W :height H)'."
  (let* ((w (max 1 (round width)))
         (h (max 1 (round height)))
         (bg (my/lifeos-canvas-hex-to-argb bg-hex))
         (entry (gethash id my/lifeos-canvas--registry))
         (same-size (and entry
                         (= (plist-get entry :width) w)
                         (= (plist-get entry :height) h))))
    (if same-size
        (let ((vec (plist-get entry :buffer))
              (img (plist-get entry :image)))
          (fillarray vec bg)
          (when image-map
            (plist-put (cdr img) :map image-map))
          entry)
      (let* ((vec (make-vector (* w h) bg))
             (img (apply #'create-image vec 'canvas t
                         :id id
                         :data-width w
                         :data-height h
                         (when image-map (list :map image-map))))
             (new-entry (list :id id :image img :buffer vec :width w :height h)))
        (puthash id new-entry my/lifeos-canvas--registry)
        new-entry))))

(defun my/lifeos-canvas-fill-rect (surface x y w h color-hex)
  "Draw a filled rectangle on SURFACE at (X, Y) of size (W, H) in COLOR-HEX."
  (let* ((sw (plist-get surface :width))
         (sh (plist-get surface :height))
         (vec (plist-get surface :buffer))
         (col (my/lifeos-canvas-hex-to-argb color-hex))
         (x0 (max 0 (round x)))
         (y0 (max 0 (round y)))
         (x1 (min sw (round (+ x w))))
         (y1 (min sh (round (+ y h)))))
    (cl-loop for row from y0 below y1
             for row-off = (* row sw) do
             (cl-loop for px from x0 below x1 do
                      (aset vec (+ row-off px) col)))))

(defun my/lifeos-canvas-fill-rounded-bar (surface x y w h color-hex &optional radius)
  "Draw a horizontally rounded pill/bar on SURFACE."
  (let* ((r (min (or radius 3) (/ (max 1 h) 2) (/ (max 1 w) 2))))
    (if (<= r 1)
        (my/lifeos-canvas-fill-rect surface x y w h color-hex)
      ;; Center body + trimmed top/bottom corners for crisp pixel rounding
      (my/lifeos-canvas-fill-rect surface (+ x r) y (- w (* 2 r)) h color-hex)
      (my/lifeos-canvas-fill-rect surface x (+ y r) w (- h (* 2 r)) color-hex)
      (cl-loop for dy from 0 below r
               for inset = (max 1 (- r dy 1)) do
               (my/lifeos-canvas-fill-rect surface (+ x inset) (+ y dy) (- w (* 2 inset)) 1 color-hex)
               (my/lifeos-canvas-fill-rect surface (+ x inset) (- (+ y h) dy 1) (- w (* 2 inset)) 1 color-hex)))))

(defun my/lifeos-canvas-vline (surface x y0 y1 color-hex &optional thickness)
  "Draw a vertical indicator line (e.g., NOW needle) on SURFACE."
  (my/lifeos-canvas-fill-rect surface x y0 (or thickness 2) (max 1 (- y1 y0)) color-hex))

(defun my/lifeos-canvas-commit (surface)
  "Flush SURFACE's ARGB32 buffer to Emacs 32 via `canvas-refresh' and return image."
  (let ((img (plist-get surface :image)))
    (when (and img (my/lifeos-canvas-available-p))
      (ignore-errors (canvas-refresh img 'reload-data)))
    img))

;;; High-Level Dual-Backend Visual Renderers (Canvas <-> SVG <-> Text)

(defun my/lifeos-canvas-stroke-border (surface color-hex)
  "Draw a crisp 1px outer border around SURFACE in COLOR-HEX."
  (let ((w (plist-get surface :width))
        (h (plist-get surface :height)))
    (my/lifeos-canvas-fill-rect surface 0 0 w 1 color-hex)
    (my/lifeos-canvas-fill-rect surface 0 (1- h) w 1 color-hex)
    (my/lifeos-canvas-fill-rect surface 0 0 1 h color-hex)
    (my/lifeos-canvas-fill-rect surface (1- w) 0 1 h color-hex)))

(defun my/lifeos-visual-progress-bar (id ratio width height fill-hex bg-hex &optional text-width)
  "Render a crisp progress bar for RATIO (0.0..1.0) using active backend.
Returns a propertized string suitable for direct insertion into `vui-text'."
  (let* ((clamped (max 0.0 (min 1.0 (float (or ratio 0.0)))))
         (backend (my/lifeos-visual-backend-effective))
         (tw (or text-width 10)))
    (pcase backend
      ('canvas
       (let ((surf (my/lifeos-canvas-acquire id width height bg-hex)))
         (my/lifeos-canvas-stroke-border surf "#5C6370")
         (when (> clamped 0.0)
           (my/lifeos-canvas-fill-rounded-bar
            surf 2 2 (max 3 (round (* clamped (- width 4)))) (max 2 (- height 4)) fill-hex 2))
         (propertize " " 'display (my/lifeos-canvas-commit surf))))
      ('svg
       (let ((s (svg-create width height)))
         (svg-rectangle s 0 0 width height :fill bg-hex :stroke "#5C6370" :stroke-width 1 :rx 3 :ry 3)
         (when (> clamped 0.0)
           (svg-rectangle s 2 2 (max 3 (round (* clamped (- width 4)))) (max 2 (- height 4))
                          :fill fill-hex :rx 2 :ry 2))
         (propertize " " 'display (svg-image s :ascent 'center))))
      (_
       (let* ((filled (round (* clamped tw)))
              (empty (- tw filled)))
         (concat (make-string filled ?█) (make-string empty ?░)))))))

(defun my/lifeos-visual-timeline-strip (id width height segments now-ratio bg-hex &optional hotspots)
  "Render a horizontal timeline strip (e.g., Today Runway or Gantt bar).
SEGMENTS is a list of plists `(:start-ratio F :end-ratio F :color HEX :label STR)'.
NOW-RATIO (0.0..1.0 or nil) draws a bright vertical NOW cursor.
HOTSPOTS is an optional Emacs `:map' spec for interactive clicks."
  (let ((backend (my/lifeos-visual-backend-effective)))
    (pcase backend
      ('canvas
       (let ((surf (my/lifeos-canvas-acquire id width height bg-hex hotspots)))
         (my/lifeos-canvas-stroke-border surf "#5C6370")
         ;; Quarter-day gridlines
         (dolist (frac '(0.25 0.5 0.75))
           (my/lifeos-canvas-vline surf (round (* frac width)) 2 (- height 2) "#4B5263" 1))
         ;; Blocks
         (dolist (seg segments)
           (let* ((x0 (max 2 (round (* (max 0.0 (min 1.0 (plist-get seg :start-ratio))) width))))
                  (x1 (min (- width 2) (round (* (max 0.0 (min 1.0 (plist-get seg :end-ratio))) width))))
                  (bw (max 3 (- x1 x0))))
             (my/lifeos-canvas-fill-rounded-bar
              surf x0 3 bw (max 2 (- height 6)) (or (plist-get seg :color) "#61AFEF") 2)))
         ;; NOW needle (bright coral-red, 3px wide for easy visibility)
         (when (and now-ratio (>= now-ratio 0.0) (<= now-ratio 1.0))
           (my/lifeos-canvas-vline surf (max 1 (min (- width 3) (round (* now-ratio width)))) 1 (- height 1) "#E06C75" 3))
         (propertize " " 'display (my/lifeos-canvas-commit surf))))
      ('svg
       (let ((s (svg-create width height)))
         (svg-rectangle s 0 0 width height :fill bg-hex :stroke "#5C6370" :stroke-width 1 :rx 4 :ry 4)
         (dolist (frac '(0.25 0.5 0.75))
           (let ((gx (round (* frac width))))
             (svg-line s gx 2 gx (- height 2) :stroke "#4B5263" :stroke-width 1)))
         (dolist (seg segments)
           (let* ((x0 (max 2 (round (* (max 0.0 (min 1.0 (plist-get seg :start-ratio))) width))))
                  (x1 (min (- width 2) (round (* (max 0.0 (min 1.0 (plist-get seg :end-ratio))) width))))
                  (bw (max 3 (- x1 x0))))
             (svg-rectangle s x0 3 bw (max 2 (- height 6))
                            :fill (or (plist-get seg :color) "#61AFEF")
                            :rx 2 :ry 2)))
         (when (and now-ratio (>= now-ratio 0.0) (<= now-ratio 1.0))
           (let ((nx (max 2 (min (- width 2) (round (* now-ratio width))))))
             (svg-line s nx 1 nx (- height 1) :stroke "#E06C75" :stroke-width 3)))
         (propertize " " 'display (apply #'svg-image s :ascent 'center
                                         (when hotspots (list :map hotspots))))))
      (_
       ;; Crisp Unicode runway fallback (48 chars wide)
       (let* ((cols 48)
              (buf (make-vector cols ?─)))
         (dolist (seg segments)
           (let* ((c0 (max 0 (min (1- cols) (round (* (plist-get seg :start-ratio) (1- cols))))))
                  (c1 (max c0 (min (1- cols) (round (* (plist-get seg :end-ratio) (1- cols))))))
                  (ch (or (plist-get seg :char) ?▓)))
             (cl-loop for i from c0 to c1 do (aset buf i ch))))
         (when (and now-ratio (>= now-ratio 0.0) (<= now-ratio 1.0))
           (aset buf (max 0 (min (1- cols) (round (* now-ratio (1- cols))))) ?┃))
         (concat "[" (apply #'string (append buf nil)) "]"))))))

(provide 'lifeos-vui-canvas)
;;; org/lifeos-vui-canvas.el ends here
