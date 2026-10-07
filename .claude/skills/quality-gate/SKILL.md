---
name: quality-gate
description: Use when checking that a change is ready to commit or ship: runs msgr-ios's gate (swift build, swift test, swiftlint --strict, swiftformat --lint) via make gate.
---

!`git status --short`

Run the project gate from the repo root:

```sh
make gate
```

`make gate` runs `swift build`, `swift test`, `swiftlint lint --strict`, and `swiftformat --lint .`. SwiftLint and SwiftFormat are skipped (not failed) when absent; say so in the report when that happens, because a skipped step proves nothing.

If `make` is unavailable, run the four commands directly in that order and stop at the first failure.

Report: PASS or FAIL, the first failing step, and the exact error lines (file:line). Do not fix anything inside this skill; hand failures back to the owning agent (core-model-specialist, design-tokens-specialist, app-shell-specialist, build-gate-specialist).

---

A skipped lint/format step is reported as skipped, never as passed.
