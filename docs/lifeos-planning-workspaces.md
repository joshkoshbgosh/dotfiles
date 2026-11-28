# Planning workspaces — proposed experience and handoff

Design brief, not an implementation or a claim of live acceptance. The user
requirements here extend the Emacs interaction design, not the conditions for
green in [the scheduling contract](../../lifeos-coordinator/specs/002-contextual-attention/scheduling-contract.md). Layouts, labels
and sequencing below are proposed defaults. Do not make learning the manual,
opening every workspace, or fixing the vault a prerequisite for using one.

## Visual walkthrough — start here

These are proposed screens, not screenshots. All examples use invented data.
Read the left side of the first screen alone: it must be useful even if you
never open the right side. Brackets denote actions, not mandatory keybindings.

### 1 · Open LifeOS when overwhelmed

```text
PC · Recover                                  │ Evidence · selected item
──────────────────────────────────────────────┼─────────────────────────────────
13:30   Start prep 14:05 · leave 14:20         │ Poster proof · due Fri 12:00
        35 min until prep [checklist]          │
                                              │ Request proof → Review → Submit
ONE MOVE                                      │       ↑ you are here
Ask Lee for the poster proof.                 │ Review depends on Lee's reply.
Why: Friday's submission needs their reply.   │ Reply time unknown.
[Open request]                                │ Not a prediction of lateness.
                                              │
DECISIONS                                     │ [Visit Org heading]
Past due     Room booking · still needed?     │ [See week]
Due soon     Poster submission · Fri 12:00    │
Known risk   Print handout · 15m short        │
                                              │
[Show 4 more decisions]     [Ready work]      │
```

Proposed ordering for **One move**: if prep/leave is due now, show that.
Otherwise choose a demonstrated deadline violation with an actionable repair;
then an actionable prerequisite for a near deadline; then a ready task.
In the example the handout has a known shortfall but **no known repair**;
asking Lee is actionable. Initial “near” horizon: seven days. Break ties by
earliest affected deadline, then stable ID. Never treat an overdue date on its
own as proof it is still the most important work. If all you know is an old
date, offer “Is this still needed?” rather than manufacture a recommendation.
Show one row per nonempty decision category, with counts for additional rows.
No known deadlines → say exactly that, not “nothing urgent.”

### 2 · Explicit layout, not hidden frame-width magic

```text
RECOVER                        [Open request]    DETAIL (same window or `|` split)
13:30 · Prep in 35m            ───────────────►  Poster proof · Fri 12:00
                                                 Request → Review → Submit
Ask Lee for the proof.                           [Visit heading] [Act]
Review needs their reply.      ◄───────────────
Past due: Room booking              [Back]       returns to same item + scroll
```

Open Recover in a single overview pane without auto-splitting the frame. Follow
standard Emacs `display-buffer` rules: reuse an already-visible detail window
(opened via explicit side-by-side toggle `|` or a workspace layout), otherwise
open detail in place with an explicit `[Back]` that restores the exact selected
item and scroll position. Narrow further by wrapping text, never hiding the
time or shrinking the font.

## Mental-state workspaces (`space-tree`)

Space-tree maps each distinct planning or execution context to a named
workspace address with a role-based window layout created lazily on entry (so
startup stays clean and working buffers are never hijacked):

| Address | Space | Mental state / question | Default layout |
| --- | --- | --- | --- |
| `(1)` | `work` | Deep work & execution — stay in working buffers | Untouched working buffer(s) |
| `(2)` | `recover` | Overwhelmed / derailed — "What is my ONE MOVE?" | `*LifeOS Recover*` (single pane; `\|` for detail, `R` replan) |
| `(3)` | `agenda` | Operational daily board — routines, timed blocks, ready, exceptions, projects | Primary LifeOS Agenda (`*Org Other Agenda*` Today board, or native `*Org Agenda*` fallback) |
| `(4 1)` | `plan` | Weekly horizon — shape week and check feasibility | `org-timegrid-week` + `*LifeOS Portfolio Review*` |
| `(4 2)` | `plan/policy` | Weekly policy — edit availability, intentions, accepted schedule | `planning.org` + `*LifeOS Portfolio Review*` |
| `(5)` | `groom` | Clarify & repair — bounded grooming without backlog drown | `*LifeOS Needs Grooming*` (`due-soon`) + `inbox.org` |
| `(6)` | `reflect` | Daily review & habits — evidence first, notes second | Today's daily note (`daily/YYYY-MM-DD.org`) + `habits.org` |

`C-c v` (`my/lifeos-workspace-switch`) opens a visual tree navigator inside
`vertico-posframe` displaying the entire `space-tree` hierarchy (`├──`/`└──`)
with active/open/new status, open buffer names, Orderless filtering across
paths and buffers, slash-path creation at arbitrary depth (e.g. `writing` or
`work/feature/tests`), `M-RET` to create a child beneath the highlighted node,
`C-.` Embark workspace actions (child, sibling, top-level, rename, delete,
reset), and a live companion buffer preview below the picker. `C-u C-c v`
rebuilds a LifeOS workspace's default layout. The active workspace path stays
always visible as a minimal frame-wide breadcrumb in the top `tab-bar`
(`✦ plan › week` with a right-aligned `C-c v switch · C-c z/x` hint), avoiding
duplication across splits or conflict with `org-sticky-header`.

## Floating discovery overlays (Embark, `which-key`, `M-x`)

Transient action, prefix, and command discovery should never disrupt the active
window layout or truncate docstrings to a single cramped line:

- **Embark (`C-.`)**: opens via `embark-completing-read-prompter` inside the
  centered `vertico-posframe` overlay (showing the target in the prompt, fuzzy
  filtering, scrolling, and `@` for direct keymap dispatch) rather than
  overtaking an existing window with `*Embark Actions*`.
- **`which-key`**: renders in a generous floating `posframe` overlay with zero
  window shift and minimal cutoff; pressing `C-h` escalates to
  `embark-prefix-help-command` inside `vertico-posframe` so large prefix maps
  can be scrolled and searched cleanly.
- **`M-x` / symbol completion**: pairs `vertico-posframe` with a live,
  word-wrapped companion docstring preview posframe for the highlighted
  candidate (`M-d` toggles, `C-M-v` / `C-M-S-v` scrolls), working identically
  across `M-x`, `C-.` Embark actions, and `describe-*`.

### 3 · Change one thing without falling into `projects.org`

```text
GROOM · due soon                  FIELD ACTION               BACK IN GROOM
Poster · [deadline: Fri] ──Act──► Change deadline… ──save──► same row, new date
       · [blocker: Lee]  ──Act──► Inspect prerequisite
       · [estimate: ?]   ──Act──► Set estimate…   ──save──► “Estimate recorded”
       · [project title] ──Open─► narrowed Org heading
                                  └───────────────Back───► same scope + position
```

One field edit never starts a full grooming wizard. If the edit removes the
row from the active filter, show why (“No longer due this week”) and select
the nearest remaining row; if empty, offer **Done**, not the entire backlog.

### 4 · Plan: zoom in, edit, see what actually changed

```text
MONTH · weeks at a glance     WEEK · intentions & time      DAY · accepted blocks
W1  Fri poster deadline ────► Thu  09–12 available ───────► 09:00–09:30  Proof
W2  Weekend hike                  10–11 class (busy)        09:30–10:00  available
W3  …                             Sat   hike (protected)    10:00–11:00  class
              ◄─ Back                         ◄─ Back

DAY · manual edit                       │ FEEDBACK · same selected task
Proof needs 45m; accepted block is 30m  │ Actual blocks: 15m short
[Extend end to 09:45] → confirm/save    │ → Task allocation: 45 / 45m covered
                                        │ Feasibility: checking new revision…
                                        │ → UNKNOWN · calendar coverage missing
                                        │ [Inspect evidence]   No overall green
```

Week/month are summaries of the selected period, not independent plans.
Use a calendar month for Month and include partial weeks at each end. A
candidate edit previews a change; it never masquerades as an accepted edit.
Lead with the **delta for this task** even when the whole plan is still unknown.

### 5 · Work: no planning screen takeover

```text
WORK BUFFER · selection and cursor stay here

──────────────────── toggleable bottom strip ────────────────────
13:30  │ Proof · clocked 12m · ~18m left │ Start prep 14:05 (35m)
       │ [Clock actions]                 │ [Departure checklist]
─────────────────────────────────────────────────────────────────
13:30 now ─── 35m usable at most ─── 14:05 prep ── 14:20 leave ── 15:00 arrive by
```

Default closed; explicit toggle opens without selecting. A care cue can use
the second line, never displacing the next transition. If locked-screen alarm
delivery hasn't been verified, checklist detail says so. **A countdown is not
a promise of an alarm.** For one prep occurrence, acceptance looks like:

```text
PC presents ───────────┐
iPhone presents → Ack ─┼──► coordinator: acknowledged → no further escalation
MacBook asleep ────────┘        └──► wakes, reconciles, does NOT ring for prep
```

### 6 · Reflect: evidence first, your interpretation second

```text
REFLECT   [Day]  Week  Month    │ JOURNAL SEED · preview only
Completed   Sent proof request │ I made progress on …
Recorded    25m on poster      │ Something that gave me energy …
Intended    Walk after class   │ Something I'd change …
Observed    No entry for walk  │
[Preview journal seed] ───────►│ [Insert once]  [Discard]
```

Week/month group by intention and show recorded time and completed outcomes.
No negative tally for unobserved activities. Keep prompts editable; allow
discarding the whole seed without changing the journal.

## Entry points by question, not by file

| Entry and question | First screen | On demand |
| --- | --- | --- |
| Orient / recover: “What deserves my attention before I settle into work?” | Next timed commitment, known overdue items needing a decision, approaching deadlines and demonstrated threats. One suggested move with its reason. Keep each list bounded; report hidden counts. | Expand horizon, inspect deadline/dependency evidence, jump to heading. Separate “still a commitment?” from “do this now.” Offer one clarification only if it could change today's choice. |
| Plan: “What am I committing to, and does it fit?” | Day: accepted blocks alongside actual availability and fixed commitments. Week: intentions, deadlines, shared time and conflicts. Month: deadlines, life-giving plans and weeks needing a closer look, not a month of task rows. Same workspace, switch horizon. | Compare explicit-plan validity with feasibility, reasons and age of evidence. Drill from month → week → day → block without losing the originating item. |
| Project / groom: “Which change would make this project actionable?” | Scoped project list (current project, threatened commitments, or intentionally select all). One finding and one useful action per row. Project detail: outcome, deadline, known blockers, next executable task, estimate/unknown. | Embark on a field for a small edit; open an indirect/narrowed Org view or jump to the real heading for a larger edit. Return to same row and filter. Finishing one useful repair counts; no inbox-zero equivalent. Raw validation remains available, not the front door. |
| Work: “What am I doing, and when must I stop?” | Keep the user's working buffer. Toggle a small non-selecting side window: time, active Org clock, estimated time left, and next transition (prep/leave if configured). If over estimate, show elapsed overrun, not a failing clock. No clock or usable estimate → say so. | Clock controls, one relevant habit/care cue, prep checklist. No portfolio, unsolicited pop-up or compulsory check-in. |
| Reflect: “Where did my time go, and what would I change?” | Day: completed work, time recorded, care/fun intentionally planned and observed, optional note. Week/month: aggregate evidence and intentions rather than repeat each day's checklist. A habits lens works without opening a journal. | Preview an editable journal seed with links; save only on request and don't duplicate or overwrite personal prose. No log means unknown, not skipped. No score, streak loss, or penalty. |

“Critical path” must say what the evidence supports: show known prerequisites
and the deadline they affect, not a claim about the user's globally optimal
move. Keep overdue, near in time, demonstrated conflict, and missing evidence
distinct even if they apply to the same item. A partial roadmap should still
help. Preserve room for rest and fun as intended uses of time, not merely
leftover capacity. Use text and simple before/after feedback, e.g. “estimate
added; this block now covers the task,” not color alone.

## Emacs interaction contract

- Space-tree remains the workspace switcher. Named entry commands recreate
  role-based layouts; bookmark-view is a convenience, not a prerequisite or
  a second owner of workspace persistence. Don't restore an entire frame
  configuration behind the user's back.
- Size by usable characters **after** choosing a readable default font for each
  machine. On a wide PC use overview + stable detail and optional evidence.
  On the laptop use one main pane, detail in its place with an explicit Back,
  and an optional shallow bottom strip. Collapse columns into labeled detail
  before truncating the deadline or shrinking type. Test actual content at the
  user's readable scale, not a 21:9 pixel breakpoint. `text-scale-increase`
  is normally buffer-local; use a frame/default-face baseline across new Org,
  agenda, file and minibuffer contexts. Preserve intentional per-buffer zoom.
- Define roles for overview, source/detail, temporary help/action, and work
  strip. Use existing `display-buffer` conventions and side windows before
  custom window managers. Refresh in place; never select a pane on a timer.
  Opening help, following a heading, applying an action and quitting detail
  must not destroy the work pane or reset selection/scroll. Only explicit
  layout entry may rearrange its workspace. Ordinary file visits elsewhere
  keep their normal behavior.
- Prefer native Org agenda markers, agenda spans/filters, narrowing, clock
  commands and existing Embark maps. Row and field have different meanings:
  acting on a due date offers date actions; on a blocker, visit prerequisite;
  on title, project/task actions. Provide keyboard field traversal and an
  equivalent row menu. Resolve edits against current Org ID/heading; if moved
  or stale, re-resolve or refuse. Don't treat displayed strings as identity.
- Manual first: after an explicit edit/save render cheap local feedback, then
  refresh more expensive checks without blocking typing. Mark pending/stale
  results and discard a result for an earlier revision. Preserve selections.
  Expose richer evidence in Plan without increasing the noise of Work or
  Recover. Later candidate suggestions remain preview/diff/accept, not silent
  rearrangement of `planning.org`.

## Baseline and gaps

### Where changes belong

| Change | Source of truth | Other repos consume |
| --- | --- | --- |
| Emacs views, navigation, actions and guidance design | dotfiles: `specs/`, this brief, Emacs Lisp config | LifeOS manual describes shipped commands, not proposals |
| Actual tasks, intentions, accepted blocks, clocks and personal records | LifeOS Org vault | Emacs edits explicitly; coordinator reads verified projections |
| Alert policy, occurrence identity, delivery, shared acknowledgement, scheduling checks | coordinator: `specs/002-contextual-attention`, `src/`, `solver/` | Emacs and device clients present the result |

Two exceptions to a literal “data only” vault: the linked Org user manual is
an intentional baseline requirement; `bin/lifeos-shortcuts` and its Deno
helper are executable device integration code. Audit their callers, vault
path assumptions and deployment before proposing a move. Don't relocate a
live phone workflow just to tidy the tree. The solver implementation already
lives in the coordinator; old dotfiles protocol notes are reference material,
not a second authoritative executable schema.

### Reconcile existing dotfiles proposals before implementation

This is an interaction brief across changes, not another implementation queue.
Use [Today/recovery](../specs/005-lifeos-today-recovery/spec.md)
for the Orient flow. Its recommendation pipeline includes active clocks and
accepted blocks; don't silently displace either with the illustrative deadline
ranking above. Decide that precedence in the change before coding. Its proposed
in-memory Today plan must not become a second editable Accepted schedule.
Use [guided weekly planning](../specs/004-guided-weekly-planning/spec.md)
for week edits and [progressive capture/grooming](../specs/007-simplify-lifeos-capture-grooming/spec.md)
for field actions. [Project releases and dependencies](../specs/006-project-release-dependencies/spec.md)
are a proposal, not proof the system knows the critical path. Reconcile these
with actual code; a feature spec is not evidence of a shipped command.

`../dotfiles/config/emacs/.config/emacs/org/lifeos-agenda.el` already has a
Today dashboard, bounded ready/exception lists, grouped project status,
heading markers and Embark actions. It mixes `NEED INFO` and `AT RISK` in a
project attention group; a sorted ready list is not a recovery assessment.
Reuse `lifeos-planning.el` grooming scopes, `lifeos-forecast.el`,
`lifeos-solver.el` and `lifeos-schedule.el`; `planning.org` already has
availability, intentions and dashboard sections including critical paths and
a four-week forecast. Inventory their actual output before adding new queries.
Built-in agenda views may satisfy a lens without another minor mode.
See [existing planner audit](../../lifeos-coordinator/specs/002-contextual-attention/existing-planner-audit.md) and
[current state](../../lifeos-coordinator/docs/current-state.md) for local versus trusted results.
Trusted portfolio/plan conclusions cannot be supplied by a prettier view.

Start discovery with the existing user manual under `../lifeos/docs/lifeos/`:
`workflows.org` → **Daily reset** already ends with choosing one action, not
cleaning the vault. The manual predates removal of the `M-;` leader. The
loaded `keys/global.el` binds `C-c g` to `my/lifeos-agenda` (`C-c a` is
the native `org-agenda` dispatcher). Cite commands by name first and verify
shortcuts against loaded config, not old examples. Before publishing revised
user guidance, audit leader references throughout the LifeOS manual; don't
assume each former command has a replacement key. The agenda offers source
visits and contextual actions including due-soon grooming on status lines.
Try that flow before designing a recovery buffer:
the proposed improvement is reducing the scanning and interpretation needed
to choose, not adding a second daily reset. `schedule-candidates.org` already
describes preview, move, exclude, undo, inspect omissions/consequences, and
explicit acceptance. Reuse that workbench; its candidate status is not the
coordinator's trusted judgment on the actual accepted blocks.

Specific reuse checks (source inspected, not a running-session test):

- Under the Emacs config, `projects/space-tree.el` and
  `projects/bookmark-view.el` are both loaded by `init.el`; the bookmark-view
  repo is present under `straight/repos/`. Existing manual save: `C-x r v`.
  `themes/fonts.el` already sets a 16-point default and defines
  `my/font-bigger`; test that first rather than building a zoom system.
  `window/popper.el` already manages transient buffers; don't route the main
  overview through Popper just to accommodate detail or help.
- `../org-other-agenda/org-other-agenda.el` in the **working tree** exposes
  TextUI sections, source-heading and synthetic targets, Embark target
  finders and post-action refresh. Wired in `org/org-other-agenda.el` as the
  primary LifeOS agenda surface (`C-c g` / `my/lifeos-agenda`) with LifeOS
  section providers (routines, Next actions, Needs attention, LifeOS status,
  and grouped Projects), while retaining native `*Org Agenda*` (`C-u C-c g` /
  `my/lifeos-agenda-native` / `C-c a d`) with shared aligned-column formatting,
  native TODO keyword coloring, targeted badge-only semantic highlights,
  relative dates, per-row hover highlighting, and Morning routine above Today's
  timed commitments. Preserve existing local changes in `../org-other-agenda/`.

## Waiting mode and device delivery

Start from an explicitly declared appointment, preparation checklist, travel
allowance and margin. Work backwards: **appointment → leave by → start prep**.
Display the time until prep, not just time until the appointment. Example:
15:00 appointment, 30 minutes travel, 10 margin, 15 prep → leave 14:20,
start prep 14:05. At 13:30 there are at most 35 minutes before prep, not 90.
Missing travel/appointment freshness → show the assumption or unknown; never
invent a bus time or promise the user can safely ignore the clock.

Cross-device alarms are a **priority delivery track**, not wallpaper or a
synonym for desktop notifications. Reuse coordinator occurrence identity,
shared acknowledge/snooze, replay, client enrollment and device presentation.
The first real acceptance target is **PC + iPhone + MacBook**, not a pair.
Verify presentation on each device. Acknowledging the occurrence on any one
stops further escalation on the others; a reconnecting device must reconcile
that acknowledgement before presenting. Verify iOS delivery on the actual
phone, including locked-screen and Focus behavior, before promising timing. Also
demonstrate with Emacs closed, one device asleep/offline, changed/cancelled
appointment, duplicate/reordered events and reconnect. Distinguish scheduled,
presented, user-acknowledged and no verified delivery. No obsolete alarm burst.
Never imply guaranteed delivery while disconnected; show fallback/limitations.
Don't silently turn on breakthrough of protected sleep. Desktop-only tests
are not cross-device acceptance. This priority does not redefine the published
desktop MVP as already complete.

Later: optional device-local signals (music, wallpaper, timers, reversible
app/site access), with explicit opt-in, override, expiry and visible device
state. Optional automatic sleep/exercise imports and meal/care observations
need source, age, consent and an off switch. Planned sleep ≠ observed sleep;
absence of a meal log ≠ a missed meal. Offer a gentler plan, don't diagnose,
restrict rest/fun, or require logging for the system to work.

## Execution slices for future agents

1. **Orient without cleanup.** Fixture: an overdue item of uncertain relevance,
   an approaching blocked deadline, a ready unrelated task, and a project
   missing metadata. From a single entry, identify a consequence and act on one
   item without seeing the whole file. Test no deadlines / stale evidence too.
2. **Stable shell and targeted grooming.** Verify repeatable entry, large text,
   both screen widths, field action, source jump and return, no focus theft.
   User can stop after one repair and see what changed. Use fixtures for writes.
3. **Manual planning feedback.** Extend existing review, not the solver.
   Exercise a still-unknown, a proven conflict, and a resolved conflict after
   a single edit. Keep local feedback useful when calendar verification fails.
4. **Work strip + departure rehearsal.** Test active/no clock, missing estimate,
   overrun, moved appointment, checklist and dismiss/restore over real work.
   In parallel with slices 1–3, scope and prototype the separate cross-device
   alarm acceptance above; do not make reliable reminders wait for journaling.
5. **Reflect and broaden.** Preview day/week/month from the same evidence;
   include non-work intentions. Only then explore sensors, ambient signals
   and suggested plan revisions under separate opt-ins.

Proposed defaults pending user review: recovery is the first entry; one
recommended move plus alternatives. Defer exact keys, fonts, pane widths and package
choice to a two-screen usability check. No live Org edits or external config
changes are authorized by this design brief.
