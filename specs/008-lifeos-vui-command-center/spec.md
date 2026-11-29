## Why

LifeOS currently splits structured task/project management across raw Org files,
point-in-time reports, and static agenda views. When executive function is low
or attention jumps rapidly between questions ("What do I do right now?", "What
needs grooming?", "Do my deadlines actually fit?", "Where are my Spec Kit
features across repos?", "What are my agents working on?"), switching files and
manually maintaining Org properties adds friction that breaks the feedback loop.

## What Changes

- Add a declarative, live-updating Emacs Command Center built on `vui.el`
  (`C-c d`, `my/lifeos-command-center`) providing Notion-style structured data
  tables over authoritative Org files (`~/Work/lifeos/`), `yibie/supertag`,
  `lifeos-planning.el`, `lifeos-solver.el`, and global GitHub Spec Kit repos.
- Keep Org files as the single durable authority: every in-table edit writes
  back atomically through `supertag-service-org-set-property` /
  `set-todo-state` / `create-node` (or guarded Org helpers), triggering live
  reconciliation via `:store-committed` and `my/lifeos-analysis-updated-hook`.
- Persist user-created saved views, column sets, filters, sorts, and groupings
  in a Git/Synctrain-synced data file (`~/Work/lifeos/views.eld`) with built-in
  defaults when absent.
- Provide an always-ready zero-friction Quick Brain-Dump bar inside the
  dashboard (`c`) that captures raw thoughts to `inbox.org` (`RET`) or creates
  structured rows pre-filled with active filter defaults (`C-RET`), while
  exempting `inbox.org` and `/daily/` from intrusive inline text diagnostics.
- Follow an **Embark-first muscle-memory design**: every row/cell action uses
  the exact same key letter inside the 2D `C-.` Embark menu (`lifeos-cell` +
  `org-marker`) and the direct table keymap, so users only need to remember
  `C-.` initially and naturally internalize direct shortcuts through use.
- Add an executive-function visual HUD (`svg.el` + `svg-lib`, with an Emacs 32
  native `:type 'canvas` / `canvas-refresh` backend adapter and `eas.el`
  interactive Vega-Lite 6 charts):
  - Visually emphasized Active Focus countdown vs. estimate;
  - Live Today Runway strip showing calendar blocks, prep/leave buffers, and
    NOW cursor (with `w` toggling `org-timegrid-week`);
  - Emergent Plan Clarity & Solver Feasibility meters that update live as each
    field is groomed, plus on-demand `Replan from now` / Portfolio actions;
  - Non-punitive self-care reminders (never a numeric score).
- Add global cross-repo GitHub Spec Kit discovery (`org/lifeos-speckit.el`)
  scanning `.specify/` and `specs/<NNN-feature>/` across configured workspace
  roots (`~/Work/`), surfacing live `tasks.md` progress rollups, Org `:SPEC_FEATURE:`
  links, and 1-key `/speckit.*` stage launches.
- Add a flexible, policy-aware Agent Delegation Cockpit (`D`, `transient.el`)
  exposing all delegation defaults (isolated git worktree by default, branch
  prefix, harness, model, permissions, Spec Kit stage, dependency check,
  usage/error guardrails, auto `diff-review` split, optional `lifeos-coordinator`
  invocation registration). Launching a delegation opens a dedicated `space-tree`
  child workspace (`work/agent/<slug>`) pairing `agent-shell` with live
  `diff-review` (real major modes, Eglot LSP, threaded comments JSON) and
  records a resumable `[[agent-shell:...]]` link on the Org heading.

## Capabilities

### New Capabilities

- `lifeos-vui-store`: Headless reactive store, typed schema registry +
  arbitrary-tag Org property auto-discovery, composable filtering/sorting/grouping,
  atomic Org write-back, and synced `.eld` view persistence.
- `lifeos-vui-table`: High-speed `vui.el` structured table with quick
  brain-dump bar, saved view tabs, filter chips, `transient` menus, responsive
  21:9 / 15" column compaction, and 2D Embark cell/row actions.
- `lifeos-vui-hud`: Live SVG / Emacs 32 Canvas HUD (focus countdown, Today
  Runway, clarity & feasibility pulse, non-punitive self-care) and `eas.el`
  interactive Gantt / Weekly Intention charts.
- `lifeos-speckit-global`: Cross-repo GitHub Spec Kit scanner, live `tasks.md`
  table & drill-down, Org ↔ Spec progress rollups, and `/speckit.*` launchers.
- `lifeos-agent-delegation`: Flexible worktree-first `transient` delegation
  cockpit spawning `space-tree` (`work/agent/<slug>`) with `agent-shell` +
  live `diff-review`, plus live `[6] Agents` status monitoring.

### Modified Capabilities

- `lifeos-planning-diagnostics`: Expose `my/lifeos-analysis-updated-hook` and
  exempt `inbox.org` / `/daily/` from noisy inline text diagnostic overlays.
- `lifeos-workspaces`: Add `work/agent/<slug>` child-space helper and integrate
  live `vui.el` lenses (`views`, upgraded `groom`).
