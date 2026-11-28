## Context

LifeOS currently exposes planning evidence through reports, but it does not have
a single operational surface for choosing the next action or recovering the rest
of a disrupted day. The new surface must combine authoritative Org state,
calendar commitments, weekly intentions, optional solver evidence, clock state,
and incomplete inbox items without turning a momentary adjustment into a change
to recurring policy.

The separate adjustable-schedule-drafts change may eventually provide accepted
and proposed plan blocks plus a guarded acceptance transaction. Today and
recovery must be useful before that change exists, while adopting its accepted
blocks and acceptance boundary when available. Solver results are asynchronous
and can be stale or unavailable, and incomplete task metadata must not leave the
user without a useful next step.

## Goals / Non-Goals

**Goals:**

- Provide one calm, responsive Recover/Today entry surface whose first screen
  anchors on the next prep/leave constraint, `ONE MOVE`, and bounded
  `DECISIONS` without requiring vault cleanup or upfront check-in.
- Produce one explained recommendation via one reconciled precedence pipeline
  and keep up to five fitting alternatives behind `[Ready work]`, with detail
  and evidence one explicit action away (side-by-side on wide PC frames,
  in-place with `[Back]` on MacBook/narrow frames).
- Apply optional remaining-time, work-mode, and protected-outcome check-in
  answers only to the current day, without rewriting weekly policy or task
  metadata.
- Support on-demand `Replan from now` over only the future portion of the day,
  preserving fixed and explicitly protected commitments and requiring
  consequence review before acceptance.
- Work with either ephemeral date-scoped session focus overrides (never a
  second editable accepted schedule) or accepted schedule-draft blocks through
  a narrow integration adapter.
- Degrade from trusted coordinator/solver evidence to local deterministic
  selection and actionable repair without overstating feasibility.

**Non-Goals:**

- Replacing Portfolio Review, weekly planning, project grooming, or detailed
  solver diagnostics.
- Automatically changing deadlines, estimates, project commitments, recurring
  availability, weekly intentions, or historical clock records.
- Guaranteeing that heuristic recommendations are globally feasible.
- Implementing the adjustable schedule-draft workbench or its Org persistence
  format as part of this change.
- Automatically accepting a recovered plan or silently dropping a commitment.

## Decisions

### Use one snapshot-backed, responsive Recover surface reusing existing Emacs tools

Recover/Today will be backed by an immutable snapshot containing the local date
and current minute, source identities, next timed transition (`appointment →
leave by → start prep` and any missing travel/freshness unknowns), fixed
commitments, accepted flexible blocks when available, active clock state,
candidate tasks, bounded decision categories (`Past due`, `Due soon`, `Known
risk`), intention progress, inbox findings, daily overrides, and the freshness
and provenance of planning evidence. Commands act on captured source identities
and refresh after mutations such as clocking or completion.

Reuse and layout contract:
- Audit and reuse existing `lifeos-agenda.el`, native Org heading markers,
  `display-buffer` window roles (`overview`, `detail`, temporary action), and
  existing Embark row/field maps before introducing a separate custom UI. Do
  not route the main overview through `window/popper.el`.
- Render only the three primary elements on the first screen (`prep/leave`
  banner, `ONE MOVE`, and bounded `DECISIONS` with one row per nonempty
  category plus hidden counts). Keep `[Ready work]` alternatives, full
  feasibility proof, weekly intention progress, and inbox items one explicit
  action away.
- Open Recover in a single overview pane without auto-splitting the frame; use
  standard `display-buffer` (`display-buffer-reuse-window`,
  `display-buffer-same-window`, and user-owned `display-buffer-alist`) plus an
  explicit side-by-side detail toggle (`my/lifeos-recover-toggle-detail`). When
  detail replaces overview in the same window, `[Back]` restores the exact
  selected item and scroll position; when overview is already visible in
  another window, detail updates in place and `[Back]` closes detail and
  focuses overview. Wrap text at the user's readable default font
  (`themes/fonts.el`) rather than hiding time constraints or shrinking type.

This keeps daily decisions anchored in one snapshot while honoring both
displays and avoiding a dense six-section wall of text when overwhelmed.

### Rank recommendations through one reconciled evidence-aware pipeline

Recommendation selection uses one reconciled, ordered candidate pipeline:

1. Imminent prep/leave transition due now.
2. Continue an active Org clock (any contrary recommendation must explain why
   switching is warranted).
3. Honor an accepted block that is current and still actionable.
4. A demonstrated deadline violation with an actionable repair, then an
   actionable prerequisite for a near deadline (initial horizon: 7 days) when
   verified dependency metadata exists (e.g., from Feature 006). Never infer a
   critical path that the data cannot establish.
5. Use a fitting placement from current coordinator/solver evidence, then a
   deterministic local ranking over ready tasks based on hard timing,
   readiness, current work mode, remaining usable time, protected outcome, and
   weekly intention deficits.
6. If no work item can be recommended safely, offer a bounded useful fallback:
   specific overdue relevance check, incomplete inbox item, nearest fixed
   commitment, or smallest blocking metadata repair.

Break ties within a tier by earliest affected deadline, then stable ID. Never
treat an overdue date on its own as proof it is still the most important work;
route bare overdue items to `DECISIONS` with an "Is this still needed?" prompt
rather than manufacturing a recommendation. When no deadlines are known, say
"No known deadlines" rather than "nothing urgent."

On-demand alternatives (`[Ready work]`) come from the same candidate set (at
most five) and disclose why they fit or what is unproved. Evidence labels
distinguish accepted-plan, coordinator/solver-backed, and local-only
recommendations. The local path was chosen over making Recover wait for a
solver because recovery must remain useful during solver failure and while task
metadata is incomplete. An arbitrary first-task fallback was rejected because
it could hide readiness, duration, or fixed-commitment conflicts.

### Keep daily check-in state date-scoped and non-authoritative

The check-in produces a date-keyed daily override object containing remaining
usable windows or minutes, current work mode, and at most one protected outcome.
It overlays recurring and weekly inputs for Today recommendation and recovery
only. It is cleared at local-day rollover or explicit reset and never writes
weekly policy, task properties, calendar data, or project metadata.

The initial implementation may retain this object only in Emacs runtime state;
loss on restart is acceptable because the answers are lightweight and explicitly
ephemeral. Persisting it in Org was rejected because that would blur observation
of today's circumstances with durable planning policy.

### Model recovery as a preview-and-accept transaction from the current minute

Recovery captures what changed using a small set of facts: completed or skipped
work, an overrun, reduced remaining capacity, changed work mode, or urgent new
work. Existing authoritative completion and clock data remain authoritative;
the disruption answers are scenario inputs rather than retroactive edits.

Replanning freezes elapsed time and starts the planning horizon at the captured
current minute. Fixed commitments are always constraints. The user can protect
accepted flexible blocks or one outcome; protection means the planner must keep
the commitment or report that the protected set is infeasible, never silently
relax it. Unprotected future proposed placements are obsolete and excluded from
the rebuilt remainder.

Every result is a preview with a categorized consequence set: stayed, moved,
deferred, and no longer fits. Acceptance is disabled until the review is shown.
This transaction boundary was chosen over immediate regeneration because users
must understand losses and trade-offs before the plan changes.

### Isolate optional schedule-draft integration behind a plan adapter

The Recover/Today core consumes a plan adapter with operations to read today's
accepted and proposed blocks, build a replan scenario, and accept a reviewed
result. When adjustable schedule drafts are present, the adapter uses accepted
blocks as plan context, discards unprotected proposed future blocks during
recovery, and delegates acceptance to the draft capability's guarded write
transaction in Org.

Without that capability, a built-in adapter derives context from Org, calendar,
clock, and available analysis, and acceptance records only date-scoped
**ephemeral session focus overrides** (remaining capacity, protected outcome,
and deferred-for-today markers). It does not synthesize accepted Org timestamps
and must not present or allow editing of an in-memory "accepted schedule." This
keeps the first release useful while preserving Org as the single editable
accepted plan.

### Separate recommendation confidence from coordinator-owned feasibility proof

Trusted scheduling checks and plan feasibility proofs are owned by the
coordinator contract; Emacs displays coordinator results or labeled local
heuristics and never claims local feasibility proof. Recover exposes evidence
as current, stale, local-only, running, or unavailable and presents plan
feasibility independently from whether a next action is useful. Stale
coordinator/solver output may be shown as context in detail but cannot be the
sole proof that an action fits. Missing metadata identifies the unproved claim
and offers source/groom actions, but metadata repair replaces the
recommendation only when no bounded actionable choice can be made safely.

This reuses the evidence semantics of Portfolio Review and avoids both false
precision and an all-or-nothing failure mode.

## Risks / Trade-offs

- [Local fallback recommends work that later proves globally infeasible] -> Label
  it local-only, check known fixed commitments and duration bounds, and avoid
  claiming global feasibility.
- [Protected items cannot all fit] -> Preserve them as constraints, report the
  conflict, and require the user to change protection or capacity explicitly.
- [Optional draft integration creates divergent behavior] -> Keep both paths
  behind the same snapshot, consequence, and acceptance contracts and run shared
  conformance tests against both adapters.
- [Date-scoped state is lost on Emacs restart] -> Keep check-in short, show when
  no override is active, and do not imply that ephemeral input is durable policy.
- [Asynchronous results race with dashboard actions] -> Tie evidence and source
  actions to request and source snapshot identities; reject superseded results.
- [A dense dashboard increases cognitive load] -> Keep recommendation and direct
  actions first, alternatives bounded, and proof details and repair guidance
  progressively disclosed.

## Migration Plan

1. **Phase A (Starting Slice — Recover without cleanup):** Audit existing
   `lifeos-agenda.el` / Embark / `fonts.el` reuse, add snapshot, prep/leave
   countdown, reconciled 6-step recommendation, bounded `DECISIONS`, and
   responsive PC/MacBook Recover surface without changing existing planning
   commands.
2. Verify Phase A with ERT fixtures and a two-screen usability check (wide PC
   split + narrow MacBook single-pane at readable scale) before finalizing
   compact keybindings against loaded config (`keys/global.el`).
3. **Phase B (On-demand Replan from now):** Add recovery preview and ephemeral
   session-override acceptance, guarded by tests proving no Org or recurring
   policy is changed implicitly and no second accepted schedule is created.
4. Register the optional schedule-draft adapter when its capability is available
   and run the same Recover and recovery contract tests against it.
5. Update the manual and daily entry points after Recover behavior is verified.

Rollback removes the Recover entry points and adapter registration. Because
daily check-in and pre-draft session overrides are ephemeral, rollback requires
no data migration; accepted Org blocks created by a future draft adapter remain
owned by that capability.

## Open Questions

- Exact compact keybindings, pane widths above the ≥54/≥40 baseline, and font
  scaling are intentionally deferred to the two-screen usability check; cite
  commands by name first and verify any added bindings against loaded config
  (`keys/global.el`).
- Should date-scoped check-in state later survive an Emacs restart in a cache
  that is still explicitly non-authoritative?
