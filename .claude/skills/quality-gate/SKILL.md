---
name: quality-gate
description: Use when checking that a change is ready to commit or ship: runs msgr-ios's gate — swift build, swift test, swiftlint --strict, its lint-selftest (`scripts/lint-selftest.sh`), swiftformat --lint, the Info.plist ATS/https check, and the app-hosted + UI tests on an iOS simulator (`make uitest`). `make gate` runs all seven.
---

!`git status --short`

## Phase manifest — declare EXACTLY these rows, in this order, from the repo root

| name | kind | argv | what it proves |
|---|---|---|---|
| `build` | check | `swift build` | every package target compiles under Swift 6 strict concurrency |
| `test` | test | `swift test` | the package XCTest targets (`MsgrAPITests`, `MsgrCoreTests`, …) |
| `lint` | check | `swiftlint lint --strict` | the strict lint rules incl. the custom ones in `.swiftlint.yml` |
| `lint-selftest` | check | `bash scripts/lint-selftest.sh` | proves the swiftlint --strict leg and each custom no_logging_* rule can go red (Makefile:64) |
| `format-check` | check | `swiftformat --lint .` | formatting |
| `plist-check` | check | `make plist-check` | regenerates `Msgr.xcodeproj` + `App/Info.plist` with xcodegen and asserts no ATS exception, an `https://` `MSGR_BASE_URL`, a `UISupportedInterfaceOrientations` list and a `CFBundleVersion` read from `CURRENT_PROJECT_VERSION` (both needed by the TestFlight upload) |
| `uitest` | test | `make uitest` | `xcodebuild test -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination 'platform=iOS Simulator,name=iPhone 15,OS=17.5'`: the app-hosted `MsgrAppTests` (bundled fonts, title font family) and the `MsgrUITests` XCUITests (tab bar order, identifiers, titles, 44pt) on a booted iOS 17 simulator |

`make gate` runs these seven legs in this order and stops at the first failure; running them as the seven phases above is the same gate with per-phase receipts. **Do not drop `uitest` and do not report it skipped**: the screen criteria of every UI ticket live only there. If the iOS 17.5 simulator runtime is missing, install it once (`xcodebuild -downloadPlatform iOS -buildVersion 17.5`) or pass `SIMULATOR=… IOS_VERSION=…`; a missing runtime is a red gate, not a skip.

swiftlint and swiftformat ARE installed on the lane host; if either is genuinely absent, report that leg SKIPPED, never passed.

Report: PASS or FAIL, the first failing phase, and the exact error lines (file:line). Do not fix anything inside this skill; hand failures back to the owning agent (core-model-specialist, design-tokens-specialist, app-shell-specialist, build-gate-specialist).

---

A skipped lint/format step is reported as skipped, never as passed. `uitest` is never skipped.
