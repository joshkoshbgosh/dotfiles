# Feature 005 Tasks — Recover & On-Demand Replan

## Phase A: Starting Slice — Recover Without Cleanup

### 1. Recover State, Reuse Audit, And Plan Boundaries

- [X] 1.1 Define immutable Recover snapshot, next-transition (`start prep` / `leave by`), recommendation, bounded decision-category, alternative, evidence-provenance, daily-override, plan-block, and source-identity data structures.
- [X] 1.2 Implement snapshot construction from current Org tasks, calendar commitments, active clock state, weekly intentions, inbox findings, and coordinator/accepted planning evidence.
- [X] 1.3 Define the plan-adapter contract for reading accepted and proposed blocks, building recovery scenarios, and accepting reviewed plans.
- [X] 1.4 Implement the built-in adapter using date-scoped ephemeral session focus overrides (never labeled or edited as a second accepted plan and never writing synthetic Org schedule timestamps).
- [X] 1.5 Add snapshot invalidation and asynchronous request guards so stale results cannot replace newer evidence or retarget source actions.
- [X] 1.6 Audit `lifeos-agenda.el`, `themes/fonts.el`, `window/popper.el`, and existing Embark target finders to reuse existing markers and field/row actions before adding new UI plumbing.

### 2. Reconciled Recommendation, Decisions, And Optional Check-In

- [X] 2.1 Implement optional date-scoped check-in capture and reset for remaining usable time, current work mode, and one protected outcome (never required on Recover entry).
- [X] 2.2 Apply daily overrides to Recover and recovery inputs without changing recurring availability, weekly intentions, or task and project metadata.
- [X] 2.3 Implement the reconciled 6-step recommendation pipeline (imminent prep/leave → active clock → current accepted block → verified deadline violation repair / near ≤7d prerequisite → coordinator/solver placement / local ready ranking → bounded fallback), earliest-deadline/stable-ID tie-breakers, and the bare-overdue "still needed?" guard.
- [X] 2.4 Generate bounded `DECISIONS` (at most one row per nonempty category: `Past due`, `Due soon`, `Known risk`, plus hidden counts and "No known deadlines" empty state) and up to five on-demand `[Ready work]` alternatives with duration, work-mode, provenance, and concise explanation data.
- [X] 2.5 Implement specific overdue-relevance, inbox, commitment-review, capture, and metadata-repair fallbacks for cases where no work recommendation is safe.
- [X] 2.6 Compute the next timed transition (`appointment → leave by → start prep`) with `[checklist]` action and explicit unknown markers when travel, prep, or appointment freshness assumptions are missing.

### 3. Responsive Recover Surface

- [X] 3.1 Render the calm 3-part Recover first screen (prep/leave banner, `ONE MOVE`, bounded `DECISIONS`), keeping `[Ready work]`, evidence/feasibility detail, weekly intention progress, and incomplete inbox items one explicit action away.
- [X] 3.2 Add direct actions for acting on or clocking `ONE MOVE`, source navigation, inspecting detail/evidence, resolving a decision row, opening `[Ready work]`, refreshing, adjusting today's overrides, entering on-demand recovery, contextual help, and quit.
- [X] 3.3 Display current, stale, local-only, running, and unavailable evidence distinctly (distinguishing coordinator proof from local heuristics).
- [X] 3.4 Preserve useful point and window context across refreshes while keeping source actions bound to the rendered snapshot.
- [X] 3.5 Implement explicit `display-buffer` layout roles: open Recover in one window without auto-splitting, reuse an open detail pane in place when visible, provide an explicit side-by-side detail toggle, make `[Back]` restore exact item/scroll (or close a separate detail pane), and wrap text without hiding time or shrinking type.

## Phase B: On-Demand Replan From Now And Draft Integration

### 4. Replan From Now (On-Demand Secondary Workflow)

- [X] 4.1 Implement guided disruption capture for completed or skipped work, overruns, reduced capacity, changed work mode, and urgent arrivals.
- [X] 4.2 Build recovery scenarios whose horizon starts at the captured current minute, preserves elapsed history, and removes unprotected future proposals.
- [X] 4.3 Add selection and enforcement of fixed commitments, protected accepted blocks, and one protected outcome, including explicit protected-set conflicts.
- [X] 4.4 Implement coordinator/solver-backed recovery and deterministic local-only recovery with bounded fallback when metadata prevents safe regeneration.
- [X] 4.5 Compute a consequence model that classifies every affected item as stayed, moved, deferred, or no longer fits and includes deadline, capacity, intention, and protection effects.
- [X] 4.6 Render consequence review before acceptance and block acceptance when review is unseen, protected items conflict, or source evidence has become stale.
- [X] 4.7 Implement explicit accept and cancel through the built-in adapter, applying pre-draft acceptance only as ephemeral session focus overrides (not a second accepted plan), refreshing Recover after acceptance, and leaving plan and Org state unchanged on cancel.

### 5. Optional Schedule-Draft Integration

- [X] 5.1 Implement optional provider discovery so Recover and recovery load and operate when adjustable schedule drafts are absent.
- [X] 5.2 Add a schedule-draft adapter that reads accepted blocks as plan context and keeps proposed blocks visibly non-authoritative.
- [X] 5.3 Delegate reviewed recovery acceptance to the schedule-draft guarded transaction, including freshness and source-conflict checks.
- [X] 5.4 Run shared plan-adapter conformance tests against the built-in adapter and a schedule-draft test provider.

## Phase C: Verification And Guidance

### 6. Verification

- [X] 6.1 Add ERT coverage for reconciled 6-step recommendation ordering, on-demand bounded alternatives, work-mode and capacity overrides, protected outcomes, intention progress, and daily rollover.
- [X] 6.2 Add ERT coverage proving useful local fallbacks for unavailable coordinator/solver evidence and incomplete nonblocking metadata.
- [X] 6.3 Add recovery tests for overruns, missed blocks, reduced capacity, changed work mode, urgent arrivals, protected conflicts, and work that no longer fits.
- [X] 6.4 Add transaction tests proving preview and cancel are read-only, acceptance requires reviewed current evidence, pre-draft state never creates a second accepted schedule, and no implicit policy or historical Org edits occur.
- [X] 6.5 Add asynchronous tests proving stale solver and source snapshots cannot replace or retarget the current Recover display.
- [X] 6.6 Add integration tests for Recover and recovery both without schedule drafts and with proposed and accepted schedule-draft blocks.
- [X] 6.7 Add ERT coverage for prep/leave countdowns, missing travel/freshness unknowns, bare-overdue "still needed?" routing, "No known deadlines" empty state, and single-pane `[Back]` item/scroll restoration.
- [X] 6.8 Perform two-screen usability verification (PC wide split ≥54+40 vs. MacBook single-pane at readable font scale) and verify any advertised keybindings against loaded config (`keys/global.el`) before marking live-accepted.

### 7. User Guidance

- [X] 7.1 Lead the daily reset workflow with zero-ceremony Recover (check next transition → act on `ONE MOVE` or resolve one `DECISIONS` item), followed by optional check-in, `[Ready work]`, and local-only fallback guidance.
- [X] 7.2 Add the on-demand `Replan from now` workflow covering disruption capture, protection, consequence review, acceptance, cancellation, and blocked-metadata recovery.
- [X] 7.3 Document ephemeral daily and session focus overrides separately from Org's single durable accepted schedule.
- [X] 7.4 Update contextual help, command-name-first references, and documentation integrity checks for all new Recover and recovery actions.
