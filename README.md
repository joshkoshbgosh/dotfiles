# Dotfiles

Personal desktop configuration and the Emacs interface to LifeOS.

| I want to… | Start here |
| --- | --- |
| Pick something to work on today | In Emacs: `C-c t` (`M-x my/lifeos-recover`) for zero-ceremony Recover & on-demand `M-x my/lifeos-replan-from-now` ([Recover guide](docs/lifeos-recover-guide.md)), or `C-c g` (`M-x my/lifeos-agenda`) for the full Org agenda dashboard. |
| See the proposed PC and MacBook layouts | [Planning workspace wireframes](docs/lifeos-planning-workspaces.md). Start with Recover; the screens are designs, not installed commands. |
| Work on that design | [Spec Kit feature index](specs/README.md). Start with **005 Today/recovery**, not the lowest feature number. |
| Find a binding or change Emacs | [init.el](config/emacs/.config/emacs/init.el) loads the modules; [keys/global.el](config/emacs/.config/emacs/keys/global.el) defines personal global keys. |
| Understand alarms or scheduling evidence | [Coordinator current state](../lifeos-coordinator/docs/current-state.md). PC, iPhone and MacBook delivery is a design target, not a verified guarantee. |

## Repository map

- [`config/`](config/) contains Stow packages. For example, `config/emacs/.config/emacs/` maps to `~/.config/emacs/`. From `config/`, preview with `stow -n -v -t ~ emacs`; omit `-n` only to apply it intentionally. No deployment is needed to read the specs.
- [`packages/`](packages/) and [`scripts/`](scripts/) hold package lists and their capture script.
- [`docs/`](docs/) holds the Emacs design and technical references. [`docs/notes/`](docs/notes/) is for personal ideas; [`docs/archive/`](docs/archive/) preserves old plans and a session transcript. Neither is an implementation queue.
- [`specs/`](specs/README.md) is the Emacs feature queue. The sibling **lifeos** repo owns personal Org records and the user manual. **lifeos-coordinator** owns the solver, scheduling evidence and device alert contracts.
