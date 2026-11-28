# AGENTS.md

My dotfiles repo, based on omarchy, and using stow

## LifeOS design workflow

Use GitHub Spec Kit for Emacs UX changes (`specs/README.md` and
`docs/lifeos-planning-workspaces.md`). Use `.specify` and `/speckit.*` in
OpenCode or the installed `speckit-*` skills in Claude and Antigravity. Review the migrated
feature's spec, plan and tasks before starting another feature. Keep runtime
device policy and proof contracts in `../lifeos-coordinator`; the Org vault
and its user manual in `../lifeos` are not a third planning tree.

Fresh LifeOS handoff: start with the **Recover wireframes** and the
**005 Today/recovery** entry in `specs/README.md`. Features 001–003 are
historical records, not requests to regenerate planning artifacts. If the
checkout has no local Spec Kit feature selection, run prerequisite checks
with `SPECIFY_FEATURE_DIRECTORY="$PWD/specs/005-lifeos-today-recovery"`.
Keep this design-first until implementation is explicitly requested.

## Repo Structure (Stow)
```
config/<package>/... → ~/<path>
- config/hypr/.config/hypr/ → ~/.config/hypr/
- config/bin/.local/bin/ → ~/.local/bin/
- config/desktop/.local/share/applications/ → ~/.local/share/applications/
```

## Stow Commands
```bash
cd ~/Work/dotfiles/config && stow -t ~ hypr bin desktop
stow -D -t ~ <package>  # remove symlinks
```

Inspect status before edits. Do not stow packages, initialize live Emacs, or write to the Org vault as part of a documentation change. Personal [ideas](docs/notes/ideas.md) are not agent tasks.
