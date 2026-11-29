# Implementation Plan — 008 LifeOS VUI Command Center

## Architectural Boundaries

1. **Org & Spec Kit Authority:** `~/Work/lifeos/*.org` remains authoritative for
   tasks, projects, schedules, clocks, and delegation metadata. Project repos'
   `.specify/` and `specs/<NNN-feature>/` remain authoritative for engineering
   specs and `tasks.md` checklists. Views are reactive projections + atomic
   write-back surfaces, never shadow databases.
2. **Offline-Resilient Coordination:** `lifeos-coordinator` integration is
   strictly asynchronous and optional; Emacs views and agent delegation remain
   100% operational when the coordinator daemon is offline.
3. **Zero-Lag `vui.el` Rendering:** Interactive toolbar controls (view tabs,
   quick brain-dump `vui-field`, search `vui-field`, filter chips, buttons) use
   native `vui` widgets; table data cells use lightweight text-propertized
   `vui-text` nodes carrying `'lifeos-cell`, `'org-marker`, and cell keymaps to
   avoid Emacs `widget.el` overhead on hundreds of rows.
4. **Emacs 32 Canvas Adapter:** Visual widgets render through
   `my/lifeos-visual-backend` (`svg` by default for crisp vector badges and
   headless ERT compatibility; `:type 'canvas` + `canvas-refresh` extension
   layer in `org/lifeos-vui-canvas.el` for high-FPS live dials, scrubbable
   timelines, and interactive graphs on Emacs 32 GUI frames).
5. **Embark-First Key Parity:** Every cell/row command shares the identical key
   binding in `my/lifeos-table-embark-cell-map` (`C-.`) and
   `my/lifeos-table-mode-map`, turning Embark into a self-teaching shortcut trainer.

## Module Layout (`config/emacs/.config/emacs/`)

| Module | Responsibility |
|---|---|
| `ui/vui.el` | `straight.el` install of `d12frosted/vui.el` & `rougier/svg-lib`, shared faces |
| `ui/eas.el` | `straight.el` install of `davidawad/eas.el` (pure-Elisp Vega-Lite 6 charts) |
| `org/lifeos-vui-store.el` | Hydration, schemas, auto-discovery, filter/sort/group, `.eld` views, Org write-back, debounced event bus |
| `org/lifeos-vui-canvas.el` | Emacs 32 `:type 'canvas` + `canvas-refresh` lifecycle, pixel buffer helpers & SVG fallback adapter |
| `org/lifeos-vui-hud.el` | Live HUD (focus countdown, Today Runway SVG/Canvas, clarity/feasibility pulse, self-care, `eas.el` Gantt & Intention specs) |
| `org/lifeos-speckit.el` | Global cross-repo `.specify` / `specs/` scanner, `tasks.md` parser, Org rollup, `/speckit.*` stage prompts |
| `org/lifeos-table.el` | `vui.el` Command Center table, brain-dump bar, responsive columns, 2D Embark, `transient` filter/sort/group/plan menus |
| `org/lifeos-delegate.el` | Flexible worktree-first `transient` delegation cockpit, `space-tree` + `agent-shell` + `diff-review` launcher, live agent monitor |
| `org/lifeos-views.el` | Entry points (`C-c d` `my/lifeos-command-center`, `my/lifeos-views-open-tag`) and 7 built-in lenses |

## Verification Strategy

- Headless ERT suites using disposable temporary Org and Git/Spec-Kit fixtures:
  - `org/lifeos-vui-store-test.el`
  - `org/lifeos-table-test.el`
  - `org/lifeos-vui-hud-test.el`
  - `org/lifeos-speckit-test.el`
  - `org/lifeos-delegate-test.el`
- Existing LifeOS ERT suites (`lifeos-planning-test.el`, `lifeos-agenda-test.el`,
  `lifeos-workspaces-test.el`, `lifeos-doc-test.el`) remain green.
- Live acceptance on both 21:9 PC and 15" MacBook frames at readable font scale.
