# Implementation plan

- `lifeos-ui`: one pure directive grammar and completion catalog. Decode JSON
  at the Node boundary with Effect Schema. Reuse `buildUdoPrompt` for dispatch.
- `dotfiles`: discover local buffers, repositories and skills; collect Org,
  Flymake and Effect UI point context. Resolve the target's HEAD before any
  branch change. Pass input on stdin, not through a shell.
- Keep deferred requests in the existing XDG JSONL queue with their original
  context and options. Leave scheduling and overnight processing out of scope.
