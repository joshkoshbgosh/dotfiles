## ADDED Requirements

### Requirement: Daily reset and disruption recovery are Recover-first
The manual SHALL direct users to the Recover/Today entry surface as the single
starting point for orienting without vault cleanup, choosing one move,
resolving bounded decisions, and optionally adjusting today's capacity/work
mode or replanning after a disruption. The daily reset and recovery guidance
SHALL lead with a zero-ceremony attention-recovery path, expected visible
outcomes, and safe fallback actions; check-in forms, multi-step replanning,
configuration, metadata, and solver troubleshooting SHALL remain optional or
secondary unless needed.

#### Scenario: User starts the day or opens Emacs overwhelmed
- **WHEN** the user opens daily reset guidance
- **THEN** the first workflow opens Recover, checks the next prep/leave constraint, acts on `ONE MOVE` or resolves one `DECISIONS` item without grooming, and presents check-in (`[Adjust today]`), `[Ready work]`, and deeper planning reports as optional follow-ups

#### Scenario: Day diverges from the plan
- **WHEN** the user opens missed-block, overrun, reduced-capacity, changed-mode, or urgent-arrival guidance
- **THEN** the workflow starts from Recover for any immediate move or decision, and then offers on-demand `Replan from now` to protect commitments, review consequences, and explicitly accept or cancel the revision

#### Scenario: Coordinator or solver evidence is unavailable
- **WHEN** recovery guidance is followed while coordinator/solver proof is stale or unavailable
- **THEN** the manual explains the local-only recommendation or recovery fallback without requiring solver repair before useful action

#### Scenario: Missing metadata blocks safe action
- **WHEN** no bounded recommendation or recovery preview can be produced because required task information is missing
- **THEN** the manual directs the user to the smallest specific repair exposed by Recover and then back to the daily workflow

### Requirement: Manual distinguishes ephemeral session overrides from durable plans
The manual SHALL explain that daily check-in overrides and pre-schedule-draft
session focus overrides expire at local-day rollover or Emacs restart, are not
a second accepted schedule, and do not rewrite weekly policy or Org scheduling
fields. It SHALL separately explain that accepted schedule-draft blocks, when
that capability is installed, use Org's single guarded durable acceptance flow.

#### Scenario: User changes remaining capacity
- **WHEN** the user consults the manual before reducing today's usable time
- **THEN** the guidance states that the change applies only to the current local day and does not alter recurring availability

#### Scenario: Schedule drafts are unavailable
- **WHEN** the user follows recovery guidance before adjustable schedule drafts are installed
- **THEN** the manual describes ephemeral session focus overrides and does not instruct the user to use nonexistent draft commands or treat ephemeral state as an accepted schedule

#### Scenario: Schedule drafts are available
- **WHEN** the user follows recovery guidance with accepted schedule-draft blocks
- **THEN** the manual identifies the guarded draft acceptance boundary and distinguishes accepted blocks from unaccepted proposals
