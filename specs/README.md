# LifeOS Emacs feature specs

[Workspace designs](../docs/lifeos-planning-workspaces.md) · [Baseline capabilities](baseline/)

Spec Kit features use `spec.md` (intent), `plan.md` (design), `tasks.md` (work), and `requirements/` (detailed scenarios). Historical records are not a new implementation queue; active proposals are not live capabilities. Numbering identifies features, not priority.

## Recommended starting slice: recovery without cleanup

Use **005** to test whether one can open LifeOS, see the next time constraint
and choose one justified action without first grooming the vault. Reuse the
existing agenda and Embark actions. Test at a readable scale in a wide split
and a single pane, including return to the same row after inspecting a blocker.
Use **007** for one-field grooming and **004** for manual weekly feedback;
neither complete capture redesign nor automatic replanning is a prerequisite.
**006** is relevant only when the recommendation relies on project dependency
evidence. Don't infer a critical path the data can't establish.

Keep the focus strip and reflection layouts in the shared workspace brief
until scoped for implementation. Cross-device alarm acceptance can proceed
independently in the [coordinator spec](../../lifeos-coordinator/specs/002-contextual-attention/spec.md).

## Feature inventory

- Historical: [001-portfolio-feasibility-review](001-portfolio-feasibility-review/spec.md)
- Historical: [002-lifeos-user-guidance](002-lifeos-user-guidance/spec.md)
- Historical: [003-adjustable-schedule-drafts](003-adjustable-schedule-drafts/spec.md)
- Proposed: [004-guided-weekly-planning](004-guided-weekly-planning/spec.md)
- Proposed: [005-lifeos-today-recovery](005-lifeos-today-recovery/spec.md)
- Proposed: [006-project-release-dependencies](006-project-release-dependencies/spec.md)
- Proposed: [007-simplify-lifeos-capture-grooming](007-simplify-lifeos-capture-grooming/spec.md)
- Active: [008-lifeos-vui-command-center](008-lifeos-vui-command-center/spec.md)
- Active: [009-context-aware-udo](009-context-aware-udo/spec.md)
