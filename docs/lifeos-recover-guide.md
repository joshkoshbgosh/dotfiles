# LifeOS Recover & On-Demand Replan — User Guide

Start here when opening Emacs at the start of the day, after an interruption,
or when overwhelmed. Recover requires **no vault cleanup**, **no upfront
check-in**, and **no solver repair** before taking one useful next step.

## 1. Zero-Ceremony Daily Reset (`M-x my/lifeos-recover`)

Open Recover with `M-x my/lifeos-recover` (global key: `C-c t` in
`keys/global.el`). The first screen shows only three things:

1. **Next timed transition** — the nearest upcoming appointment worked
   backwards into `start prep` and `leave by` (with `[checklist]`), or
   explicit `unknown` markers when travel, prep, margin, or calendar freshness
   assumptions are missing. A countdown is not a promise of an alarm.
2. **`ONE MOVE`** — a single explained recommendation with its concise reason
   and primary action (`x` / `c` to start or clock it, `v` to visit its Org
   heading, `RET` to inspect evidence/detail).
3. **Bounded `DECISIONS`** — at most one row per nonempty category (`Past due`
   with `"still needed?"`, `Due soon`, `Known risk`), plus counts for hidden
   items. When no deadlines exist, Recover explicitly displays
   `No known deadlines`.

### Reconciled Recommendation Order

Recover chooses `ONE MOVE` in one consistent order:

1. Imminent `start prep` / `leave by` transition due now (with switch note if
   an Org clock is running).
2. Continuing an active Org clock.
3. Honoring a current accepted schedule block that is still actionable.
4. A demonstrated deadline violation with an actionable repair, then an
   actionable prerequisite for a near (≤7 days) deadline when verified Org
   dependency data exists.
5. A current coordinator/solver placement, then deterministic local ranking
   over ready tasks (respecting protected outcome, work mode, remaining time,
   and weekly intention deficits).
6. A bounded fallback (overdue relevance check, inbox item, upcoming
   commitment review, smallest blocking metadata repair, or capture).

Bare overdue dates are never promoted automatically as urgent; they appear
under `Past due` with a `"still needed?"` prompt.

### Optional Follow-Ups (One Action Away)

- **`[Ready work]` (`w`, `M-x my/lifeos-recover-show-ready-work`)**: view up
  to five fitting alternatives with duration, work mode, provenance, and
  unproved notes.
- **`[Adjust today]` (`a`, `M-x my/lifeos-recover-check-in`)**: optional
  date-scoped check-in for remaining usable minutes, current work mode
  (`Deep`, `Shallow`, `Errand`, `Social`), and at most one protected outcome.
  Reset anytime with `C` (`M-x my/lifeos-recover-reset-override`).
- **`[Evidence & more]` (`e`, `M-x my/lifeos-recover-show-secondary`)**: full
  evidence state (`CURRENT`, `STALE`, `LOCAL ONLY`, `RUNNING`, `UNAVAILABLE`),
  weekly intention progress, accepted vs. proposed blocks, and incomplete
  inbox items.
- **Local-only fallback**: when coordinator/solver evidence is stale, running,
  or unavailable, Recover labels the recommendation `LOCAL ONLY` and uses
  deterministic local selection without claiming global feasibility. When
  missing metadata prevents any safe choice, Recover points to the smallest
  blocking repair action.

### Explicit Window Layout (No Auto-Splitting Magic)

- **Single-pane entry**: `M-x my/lifeos-recover` opens only `*LifeOS Recover*`
  in the current window and never auto-splits your frame behind your back. Text
  wraps cleanly without hiding time constraints or shrinking type.
- **Explicit side-by-side detail**: press `|` (`M-x my/lifeos-recover-toggle-detail`)
  anytime to open or close a side-by-side `*LifeOS Recover Detail*` pane using
  standard Emacs `display-buffer`. Once a detail window is visible (via `|` or
  a saved `space-tree` / `bookmark-view` layout), subsequent detail actions
  (`RET`, `w`, `e`, `l`) automatically reuse that window in place.
- **Window-state-aware `[Back]` (`b`, `M-x my/lifeos-recover-back`)**: when
  detail replaced overview in the same window, `[Back]` restores the overview
  at the exact selected row and scroll position; when overview is already
  visible in another window, `b` closes detail and focuses overview.
- **Standard Emacs customization**: users who want detail in a side window by
  default can configure `display-buffer-alist` for `\*LifeOS Recover Detail\*`
  or `my/lifeos-recover-detail-display-action`.

## 2. On-Demand `Replan from now` (`M-x my/lifeos-replan-from-now`)

Invoke `M-x my/lifeos-replan-from-now` (or `R` inside Recover) when the day
diverges due to a missed block, overrun, reduced capacity, changed work mode,
or urgent arrival:

1. **Capture disruption facts** — overrun minutes, reduced remaining capacity,
   changed work mode, completed/skipped items, or urgent new work. These are
   scenario inputs only; completed work, clock history, recurring policy, and
   Org deadlines/estimates are never retroactively altered.
2. **Horizon & protections** — recovery freezes elapsed history, starts from
   the captured current minute, discards obsolete unprotected future proposals,
   always preserves fixed commitments, and lets you protect eligible accepted
   blocks and at most one protected outcome. If protected commitments cannot
   all fit, recovery reports the protected-set conflict and blocks acceptance
   until you adjust protection or capacity.
3. **Consequence review** — every recovery produces a read-only preview
   categorizing affected work into **Stayed**, **Moved / Placed**,
   **Deferred**, and **No Longer Fits**, plus deadline, capacity, intention,
   and protection effects. If missing metadata prevents safe regeneration,
   recovery preserves known commitments and surfaces a specific metadata-repair
   fallback.
4. **Explicit accept or cancel** — acceptance (`a`,
   `M-x my/lifeos-replan-accept-command`) is blocked until consequence review
   has been shown, no protected conflicts remain, and source evidence is fresh.
   Cancelling (`c` / `q`, `M-x my/lifeos-replan-cancel-command`) leaves plan
   and Org state completely unchanged.

## 3. Ephemeral Session Overrides vs. Org's Single Accepted Schedule

- **Ephemeral daily check-in and pre-draft session focus overrides** (used by
  `[Adjust today]` and by `Replan from now` when adjustable schedule drafts are
  not active) live only in Emacs runtime memory keyed by the local date. They
  expire at local-day rollover or Emacs restart, never rewrite `planning.org`
  recurring availability, weekly intentions, or Org `SCHEDULED` fields, and
  are **never** a second editable accepted schedule.
- **Durable accepted schedule blocks** (when adjustable schedule drafts are
  installed and active) remain solely in Org's canonical `Accepted schedule`
  subtree in `planning.org`. Accepted blocks are authoritative plan context;
  unaccepted draft proposals are visibly labeled non-authoritative; and
  accepted recovery revisions delegate to the guarded schedule-draft
  acceptance transaction (`my/lifeos-schedule-accept`) with its freshness and
  source-conflict checks.

## 4. Command Reference (Command Names First)

| Command | Context / Key | Purpose |
| --- | --- | --- |
| `M-x my/lifeos-recover` | Global `C-c t` | Open calm 3-part Recover surface |
| `M-x my/lifeos-recover-refresh` | Recover `g` / `r` | Refresh snapshot preserving point/scroll |
| `M-x my/lifeos-recover-act-on-move` | Recover `x` / `c` | Act on or clock `ONE MOVE` |
| `M-x my/lifeos-recover-visit-source` | Recover `v` | Visit snapshot-bound Org heading |
| `M-x my/lifeos-recover-inspect-at-point` | Recover `RET` | Inspect evidence/detail for item at point |
| `M-x my/lifeos-recover-resolve-decision` | Recover `d` | Resolve decision row (visit/done/cancel/defer) |
| `M-x my/lifeos-recover-show-ready-work` | Recover `w` | Show up to 5 fitting alternatives |
| `M-x my/lifeos-recover-show-checklist` | Recover `l` | Show prep/leave checklist and unknowns |
| `M-x my/lifeos-recover-show-secondary` | Recover `e` | Show full evidence, intentions, and inbox |
| `M-x my/lifeos-recover-check-in` | Recover `a` | Optional date-scoped daily check-in |
| `M-x my/lifeos-recover-reset-override` | Recover `C` | Clear today's ephemeral overrides |
| `M-x my/lifeos-recover-back` | Detail `b` / `q` | Return to overview (restore item/scroll) or close detail |
| `M-x my/lifeos-recover-toggle-detail` | Recover `\|` | Explicitly toggle side-by-side detail pane |
| `M-x my/lifeos-recover-help` | Recover `h` / `?` | Open Recover contextual help |
| `M-x my/lifeos-replan-from-now` | Recover `R` | Start on-demand `Replan from now` |
| `M-x my/lifeos-replan-accept-command` | Review `a` | Explicitly accept reviewed recovery |
| `M-x my/lifeos-replan-cancel-command` | Review `c` / `q` | Cancel review leaving state unchanged |
| `M-x my/lifeos-replan-help` | Review `h` / `?` | Open Replan contextual help |
