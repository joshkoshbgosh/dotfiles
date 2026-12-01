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

## Emacs UI & LifeOS UX Guardrails
- **100% `@effect/ui-emacs` (`vui.el` retired):** LifeOS interactive UI lives in standalone `~/Work/lifeos-ui` (and `~/Work/infocast`, `~/Work/review-workbench`), never putting `node_modules/` inside stowed `config/emacs/`. Keep only thin Elisp host bridges and the headless Org data layer (`org/lifeos-vui-store.el`) in `dotfiles`.
- **Local `effect-ui-emacs` precedence:** `ui/effect-ui.el` must prefer `~/Work/effect-ui-emacs/elisp` over `straight`'s cached clone.
- **Emacs daemon startup:** Emacs runs via `emacs-daemon` + `emacs-client`; startup UI hooks must handle `server-after-make-frame-hook` (not just `emacs-startup-hook`).
- **Low-cognitive-load LifeOS design:** Treat Fuel & Rhythm pillars (food, water, meditation, music, sleep) as first-class non-punitive steering inputs. Minimize working-memory load (1 recommended next step, max 3 upcoming items, progressive 1-field grooming with live Clarity % delta, data-driven `"Should I do X?"` cards). Keep friction capture (`C-c F`) and Morning Digest attention-aware (never interrupt while clocked in).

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
