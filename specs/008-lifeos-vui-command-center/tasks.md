# Tasks — 008 LifeOS VUI Command Center

## Phase 0 — Spec Kit Setup
- [x] Create `specs/008-lifeos-vui-command-center/{spec.md,plan.md,tasks.md}`
- [x] Register feature `008` in `specs/README.md`

## Phase 1 — `vui.el` Foundation, Reactive Store & Notion-Like Structured Tables
- [x] Add `ui/vui.el` (`d12frosted/vui.el` + `rougier/svg-lib` + theme faces) and `ui/eas.el` (`davidawad/eas.el`)
- [x] Expose `my/lifeos-analysis-updated-hook` in `org/lifeos-planning.el` & `org/lifeos-solver.el`; exempt `inbox.org` / `/daily/` from noisy inline text diagnostics
- [x] Build `org/lifeos-vui-store.el` (hydration, schemas, arbitrary-tag property auto-discovery, typed filters, multi-column sort, grouping + rollups, atomic Org write-back, `~/Work/lifeos/views.eld` persistence, debounced event bus)
- [x] Build `org/lifeos-table.el` (`vui.el` live table, brain-dump bar, filter chips, `transient` menus, responsive widths, Embark-first 2D cell keymaps)
- [x] Build `org/lifeos-views.el` (multi-lens Command Center + Any-Supertag opener)

## Phase 2 — Executive-Function Visual HUD, Emacs 32 Canvas Adapter & `eas.el` Charts
- [x] Build `org/lifeos-vui-canvas.el` (Emacs 32 `:type 'canvas` + `canvas-refresh` surface manager with automatic `svg.el` fallback)
- [x] Build `org/lifeos-vui-hud.el` (Active Focus countdown bar/dial, Today Runway with prep/leave buffers & NOW needle, Plan Clarity & Feasibility meters, non-punitive Self-Care pulse, `eas.el` Deadline Gantt & Weekly Intention specs, live Groom & Clarify feedback split)

## Phase 3 — Global GitHub Spec Kit Lens & Policy-Aware Agent Delegation
- [x] Build `org/lifeos-speckit.el` (cross-repo `.specify`/`specs/` scanner, `tasks.md` parser, Org `:SPEC_FEATURE:` progress rollup, `/speckit.*` stage launcher)
- [x] Build `org/lifeos-delegate.el` (flexible worktree-first `transient` Delegation Cockpit exposing all defaults, dependency/usage/error guardrails, `space-tree` `work/agent/<slug>` launcher pairing `agent-shell` + live `diff-review`, optional `lifeos-coordinator` registration, live Agents lens)

## Phase 4 — Workspace Unification, Keybindings & Verification
- [x] Wire `C-c d` in `keys/global.el`, agent child-workspace helper + upgraded `groom`/`views` in `org/lifeos-workspaces.el`, and module loads in `init.el`
- [x] Add and run headless ERT suites (`lifeos-vui-store-test.el`, `lifeos-vui-command-center-test.el`) plus existing LifeOS regression suites
- [x] Update `docs/lifeos-current-system.md` module map and verify clean git diff
