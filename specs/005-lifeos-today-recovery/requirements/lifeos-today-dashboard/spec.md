## ADDED Requirements

### Requirement: Recover is a calm, responsive first screen
LifeOS SHALL provide one Recover/Today entry surface whose first screen presents
only: (1) the next timed commitment worked backwards into `start prep` and
`leave by` (or an explicit unknown when travel/prep assumptions are missing),
(2) `ONE MOVE` with its concise reason and primary action, and (3) a bounded
`DECISIONS` list showing at most one row per nonempty category (`Past due`,
`Due soon`, `Known risk`) plus counts for hidden items. Additional detail
(item evidence, feasibility proof, up to five fitting alternatives behind
`[Ready work]`, weekly intention progress, and incomplete inbox items) SHALL
remain one explicit action away rather than stacked inline above the fold.

Opening Recover SHALL display only the overview buffer in the current window
without automatically splitting the frame. Detail views SHALL use standard
Emacs `display-buffer` rules (reusing `*LifeOS Recover Detail*` in place if
already visible in another window, and otherwise opening in the same window by
default unless customized via `display-buffer-alist`). LifeOS SHALL provide an
explicit command to toggle a side-by-side detail pane on demand and a `[Back]`
action that restores the exact selected item and scroll position when detail
replaced overview (or closes detail and focuses overview when both are visible).
Narrow screens SHALL wrap text rather than hide time constraints or shrink
type.

Direct actions SHALL include acting on or clocking the recommendation, visiting
its source, inspecting detail/evidence, toggling a side-by-side detail pane,
resolving a decision row, opening `[Ready work]`, refreshing, adjusting today's
ephemeral overrides, entering on-demand recovery, and opening contextual help.

#### Scenario: User opens Recover and toggles or drills into detail
- **WHEN** the user invokes Recover on a laptop or desktop frame
- **THEN** Recover opens overview alone without auto-splitting, inspecting detail in place returns via `[Back]` to the exact selected item and scroll position, and explicitly toggling detail side by side reuses that detail pane for subsequent inspections

#### Scenario: Next appointment has prep and travel time
- **WHEN** an upcoming appointment defines travel, margin, and prep allowances
- **THEN** the top banner displays time until `start prep` and `leave by` with a `[checklist]` action rather than only time until the appointment, and marks missing travel or freshness assumptions as unknown

#### Scenario: User acts on the recommendation
- **WHEN** the user starts, opens, or clocks the displayed recommendation
- **THEN** LifeOS uses the captured source identity, performs the requested Org action, and refreshes Recover from current state

### Requirement: Recommendations follow one reconciled precedence and guard overdue items
Recover SHALL select `ONE MOVE` using this ordered pipeline:
1. Imminent prep/leave transition due now.
2. Continuing an active Org clock (any contrary recommendation MUST explain why switching is warranted).
3. Honoring a current accepted block that is still actionable.
4. A demonstrated deadline violation with an actionable repair, then an actionable prerequisite for a near deadline (initial horizon: 7 days) when verified dependency data exists.
5. A current coordinator/solver placement, then deterministic local ranking over ready tasks accounting for hard timing, remaining usable time, current work mode, protected outcome, and weekly intention deficits.
6. A bounded fallback (specific overdue relevance check, inbox item, commitment review, or smallest blocking metadata repair).

Ties within a tier SHALL break by earliest affected deadline, then stable ID.
Recover SHALL NOT treat an overdue date alone as proof that an item is still the
most important work; bare overdue items SHALL appear in `DECISIONS` with a
"still needed?" prompt instead of manufacturing a recommendation. When no
deadlines are known, Recover SHALL state "No known deadlines" rather than
"nothing urgent."

Up to five fitting alternatives SHALL be available on demand via `[Ready work]`
from currently actionable work. Each choice SHALL identify its evidence
provenance and explain why it fits; an unproved fit MUST be labeled rather than
presented as coordinator/solver-proved.

#### Scenario: Imminent prep overrides ongoing work
- **WHEN** a configured prep or leave transition is due now while another task is active or ready
- **THEN** Recover surfaces the prep/leave transition as `ONE MOVE` with its checklist action rather than burying it below task recommendations

#### Scenario: Bare overdue item exists alongside an actionable near-deadline prerequisite
- **WHEN** an older task has only a past-due date and a near deadline has an actionable prerequisite
- **THEN** Recover recommends the actionable prerequisite as `ONE MOVE` and lists the past-due item under `DECISIONS` with a "still needed?" prompt

#### Scenario: Current coordinator/solver placement fits
- **WHEN** current coordinator/solver evidence places an actionable task within the remaining usable day and known constraints (and no higher-tier item applies)
- **THEN** Recover may recommend that task and labels the recommendation as solver-backed with a concise reason

#### Scenario: User wants a different fitting action
- **WHEN** the recommended task is unsuitable and the user opens `[Ready work]`
- **THEN** Recover presents a bounded ordered set of up to five alternatives with duration, work-mode, and evidence explanations

#### Scenario: A clock is already active
- **WHEN** Recover opens while an actionable task is being clocked and no prep/leave transition is due now
- **THEN** continuing the active task is considered before starting a different task and any contrary recommendation explains why switching is warranted

### Requirement: Daily check-in overrides are ephemeral
LifeOS SHALL let the user provide remaining usable time, current work mode, and at
most one protected outcome for the current local day. These answers SHALL overlay
Today and recovery calculations only, SHALL NOT rewrite recurring or weekly
policy or task and project metadata, and SHALL expire at local-day rollover or an
explicit reset.

#### Scenario: Capacity drops for the rest of today
- **WHEN** the user records less remaining usable time in the daily check-in
- **THEN** Today refreshes recommendations and feasibility using the override while leaving recurring availability unchanged

#### Scenario: Work mode changes
- **WHEN** the user changes today's work mode
- **THEN** subsequent recommendations prefer compatible work and the weekly policy remains unchanged

#### Scenario: Day rolls over
- **WHEN** the local date changes after a daily override was recorded
- **THEN** LifeOS excludes the prior day's override from the new Today snapshot

### Requirement: Today integrates with plans before and after schedule drafts
Today SHALL consume accepted schedule blocks when adjustable schedule drafts are
available. When they are unavailable, Today SHALL derive fixed commitments,
accepted current work, and recommendations from current Org, calendar, clock,
daily override, and available planning evidence without requiring a schedule
draft or inventing accepted Org timestamps. Pre-schedule-draft state SHALL
remain strictly ephemeral session overrides (remaining time, work mode,
protected outcome, and deferred-for-today markers) and MUST NOT be presented or
edited as a second accepted schedule.

#### Scenario: Accepted draft exists
- **WHEN** adjustable schedule drafts provide accepted blocks for today
- **THEN** Today displays those blocks as accepted work and considers the current accepted block before unrelated flexible work

#### Scenario: Schedule drafts are not installed
- **WHEN** no schedule-draft provider is available
- **THEN** Today remains fully openable and actionable using its built-in plan adapter

#### Scenario: Only proposed draft blocks exist
- **WHEN** a schedule draft has proposed but unaccepted blocks
- **THEN** Today distinguishes them from accepted work and does not represent them as commitments

### Requirement: Missing evidence does not make Today useless
Today SHALL classify planning evidence as current, stale, local-only, running, or
unavailable. If solver evidence or nonessential metadata is unavailable, Today
SHALL use a deterministic local selection that respects known fixed commitments
and SHALL label unproved feasibility. If no work item can be selected safely, it
SHALL offer a specific useful fallback and the smallest relevant repair action.

#### Scenario: Solver is unavailable but actionable work is known
- **WHEN** the solver is unavailable and a ready task has a known duration that fits before the next fixed commitment
- **THEN** Today recommends from deterministic local evidence, labels it local-only, and does not claim global feasibility

#### Scenario: Metadata is incomplete but does not block selection
- **WHEN** some planning metadata is incomplete but a bounded actionable task can still be selected safely
- **THEN** Today keeps useful work primary and presents metadata repair as a secondary action

#### Scenario: No task can be selected safely
- **WHEN** missing duration, readiness, or source evidence prevents a bounded work recommendation
- **THEN** Today offers a specific inbox-processing, commitment-review, capture, or metadata-repair action instead of displaying an empty recommendation

### Requirement: Today snapshots and actions are freshness-safe
Every rendered Today dashboard SHALL associate recommendations, plan context,
source actions, and feasibility with one snapshot identity. Newer input SHALL
mark the display stale, and an asynchronous response for an older request MUST
NOT replace newer accepted evidence or silently retarget an action.

#### Scenario: Org changes while Today is open
- **WHEN** authoritative Org input changes after the displayed snapshot was built
- **THEN** Today marks affected evidence stale until refreshed and retains source links tied to the displayed snapshot

#### Scenario: Older solver response arrives late
- **WHEN** a superseded solver request returns after a newer Today snapshot exists
- **THEN** LifeOS rejects it as current evidence and does not replace the newer recommendation
