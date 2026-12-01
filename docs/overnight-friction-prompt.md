# Overnight Flow-Interruption Triage Prompt

Use this prompt with `/schedule` (e.g., nightly at `0 3 * * *`) or an overnight agent session to resolve flow interruptions captured via `C-c F` (`my/friction-capture`) without ever interrupting the user during the day.

---

## Prompt

Read `$XDG_STATE_HOME/lifeos/friction-queue.jsonl` (default `~/.local/state/lifeos/friction-queue.jsonl`) for entries where `"status": "pending"`.

For each pending item:
1. **Check whether Emacs or existing dotfiles already solve it cleanly** (a built-in command, Embark action, Corfu/Vertico binding, or installed package).
   - If YES: classify as `"kind": "existing_tool"` and write a crisp 1–2 sentence `"howToUse"` explanation with exact keystrokes.
2. **If it is a real config/code friction or bug in `~/Work/dotfiles`, `~/Work/effect-ui-emacs`, `~/Work/infocast`, or `~/Work/review-workbench`:**
   - Fix it cleanly on a dedicated git branch (e.g. `overnight/fix-<id>`) with an automated test (ERT or Vitest) proving the fix.
   - Never touch the Org vault (`~/Work/lifeos/`) or push to remotes without authorization.
   - Classify as `"kind": "fixed"` with `"summary"` and `"branchOrCommit"`.
3. **If you genuinely need a decision from the user:**
   - Do NOT guess destructively. Classify as `"kind": "needs_followup"` with a single concise `"followupQuestion"` (the user will reply asynchronously from `*LifeOS Morning Digest*` when available).

Write all new resolutions into `$XDG_STATE_HOME/lifeos/morning-digest.json` in format:
```json
{
  "format": "lifeos-morning-digest/1",
  "updatedAt": "2026-11-30T03:15:00-0500",
  "items": [
    {
      "id": "fr-...",
      "originalNote": "...",
      "kind": "fixed | existing_tool | needs_followup",
      "summary": "...",
      "howToUse": "optional exact shortcut or command",
      "branchOrCommit": "optional branch name",
      "followupQuestion": "optional single question",
      "acknowledged": false
    }
  ]
}
```
And mark processed lines in `friction-queue.jsonl` as `"status": "triaged"` (or append triage markers).
