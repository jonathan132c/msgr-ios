---
name: run-format
description: Use when applying SwiftFormat to the whole tree (rewrites files in place).
disable-model-invocation: true
---

!`git status --short`

Apply the project formatter:

```sh
make format
```

This rewrites Swift files in place using .swiftformat. Run it on a clean or committed tree so the formatting diff is reviewable on its own. If swiftformat is not installed, the target skips; report that rather than claiming the tree is formatted.

Afterwards show `git diff --stat` and run /quality-gate.
