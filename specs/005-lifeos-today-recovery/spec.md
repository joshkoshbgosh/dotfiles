## Why

LifeOS has reports for planning and troubleshooting but no single daily surface
for deciding what to do now, and no first-class workflow for recovering after a
day diverges from the plan. Recovery currently demands model repair and report
interpretation at the moment the user has the least executive capacity.

## What Changes

- Add a single LifeOS Recover/Today entry surface whose first screen shows only
  three things: the next timed transition (`start prep` / `leave by` worked
  backwards from the next appointment), `ONE MOVE` with a concise reason and
  primary action, and a bounded `DECISIONS` list (one row per nonempty category
  — `Past due` with "still needed?", `Due soon`, `Known risk` — plus hidden
  counts).
- Keep additional detail one explicit action away using standard Emacs
  `display-buffer` conventions rather than automatic frame-width guessing:
  opening Recover displays a single overview pane without auto-splitting the
  frame, detail opens in place with `[Back]` returning to the same item and
  scroll position (or reuses an already-visible detail window when opened via
  an explicit side-by-side toggle or saved workspace layout). Place fitting
  alternatives behind `[Ready work]`, and keep weekly intention progress, full
  feasibility proof, and inbox items secondary rather than above the fold.
- Reconcile recommendation precedence before coding: imminent prep/leave due
  now → active clock → current accepted block → demonstrated deadline violation
  with actionable repair / actionable prerequisite for a near (≤7d) deadline
  (when verified dependency evidence exists) → coordinator/solver placement or
  local ready-task ranking → bounded fallback. Never treat a bare overdue date
  as proof of urgency.
- Keep lightweight daily check-in (remaining usable time, current work mode,
  and one protected outcome) and `Replan from now` strictly on-demand secondary
  actions; opening Recover never requires check-in inputs or replanning.
- Keep `Replan from now` recording what happened, preserving fixed and
  explicitly protected commitments, discarding obsolete proposed placements,
  rebuilding the remainder from the current minute, and summarizing what
  stayed, moved, was deferred, or no longer fits before acceptance.
- When adjustable schedule drafts are absent, store ephemeral recovery and
  check-in state only as non-authoritative session focus overrides (never as a
  second editable "accepted plan").
- Reuse existing `lifeos-agenda.el`, Org heading markers, and Embark field/row
  actions before adding a separate UI or custom keymap.
- Keep metadata repair secondary unless missing information prevents a safe next
  recommendation; always provide a useful fallback when proof is unavailable.
- Update daily-reset and troubleshooting guidance to lead with zero-ceremony
  Recover (one move or one decision), followed by optional check-in and
  replanning.

## Capabilities

### New Capabilities

- `lifeos-today-dashboard`: A calm, responsive Recover/Today first screen with
  next prep/leave transition, one explained move, bounded decisions, on-demand
  evidence/detail and alternatives, and contextual actions.
- `replan-from-now`: On-demand guided disruption capture, protected-commitment
  selection, future-plan regeneration, consequence review, and explicit
  acceptance.

### Modified Capabilities

- `lifeos-user-manual`: Daily reset and failure recovery become Recover-first,
  with optional check-in, replanning, and troubleshooting details deferred
  until needed.

## Impact

- Emacs Recover/Today entry surface (reusing `lifeos-agenda.el` / Embark where
  fit), responsive PC split / MacBook single-pane layout, ephemeral session
  override state, reconciled recommendation pipeline, clock integration, source
  navigation with `[Back]`, and on-demand recovery workflow.
- Integration with accepted schedule drafts when available; Recover must remain
  fully usable without schedule drafts and without introducing a second
  accepted schedule.
- Coordinator/solver and local heuristic refresh triggers from the current
  minute, plus plain-language consequence summaries and stale-evidence handling.
- ERT, integration, and two-display usability checks for prep/leave countdowns,
  overdue-date guards, overruns, missed blocks, reduced capacity, changed work
  mode, urgent arrivals, infeasibility, and unavailable coordinator/solver
  evidence.
