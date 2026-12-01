# Context-aware udo

From a source buffer, `C-c X` accepts ordinary prose or whitespace-delimited
directives. Completion should stay quiet for prose. A request can select a
repository, attach bounded excerpts, invoke a workflow, or override settings
without writing defaults. Unknown explicit buffers and repositories are errors,
not permission to guess. Repeated settings use the last value.

`C-c F` and `#later` park a request without branching or starting a session.
`#review` is opt-in: ordinary background completion should not focus a window.
No change to the Org vault or global keymap is required.
