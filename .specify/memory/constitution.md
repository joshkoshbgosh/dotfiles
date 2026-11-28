# Dotfiles design principles

## Scope and ownership

This repository configures the desktop and Emacs. For LifeOS, Org in the
sibling vault owns durable knowledge and the accepted plan. The coordinator
owns scheduling checks, operational policy and cross-device alert state.
Emacs may display those results; a dashboard is not an independent task store,
alarm service or source of feasibility proof.

## Decisions before implementation

Use the numbered Spec Kit feature that owns the behavior. Distinguish existing
commands, proposed behavior, fixture results and live acceptance. Reuse Org,
the existing planner and Emacs actions before adding another interface. Keep
one editable accepted plan; candidate review is explicit, not a silent write.

## A usable first screen

Support a useful choice with incomplete data. Explain the reason for a
recommendation; do not require global grooming. Preserve readable type, focus,
and a predictable way back on both displays. Show missing evidence as unknown.
Progress, care and leisure are not a score. Additional detail belongs one
explicit action away, not in front of the user's work.

## Verification and change control

Inspect the worktree and preserve unrelated changes. Use disposable fixtures
for tests that write. Verify bindings against loaded config sources; check the
user-facing result on the appropriate device before calling it live-accepted.
Never treat a docs cleanup as permission to stow, sync calendars, run live
Emacs initialization, or modify the user's Org records. Record changes to these
principles with the feature decision that motivates them.
