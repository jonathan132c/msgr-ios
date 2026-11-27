---
name: quality-gate
description: "Use when checking that msgr-ios is ready to commit or ship: run every phase in the committed gate plan, including coverage, app-hosted tests, UI tests, and framework validation."
---

!`git status --short`

## Phase manifest

`.claude/gate-plan.json` is the contract. This table documents its exact names, kinds, arguments, working directories, and order. Update both together when the gate changes.

| name | kind | argv | cwd |
|---|---|---|---|
| build | check | `swift build` | . |
| gate-checks | check | `make gate-checks` | . |
| uitest-prepare | check | `make uitest-prepare` | . |
| uitest-build | check | `xcodebuild build-for-testing -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination 'platform=iOS Simulator,name=iPhone 15,OS=17.5' -derivedDataPath .build/DerivedData -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates` | . |
| test | test | `swift test --enable-code-coverage` | . |
| coverage-check | test | `make coverage-check` | . |
| uitest | test | `python3 scripts/ci/ui-tests.py --mode focused -- xcodebuild test-without-building -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination 'platform=iOS Simulator,name=iPhone 15,OS=17.5' -derivedDataPath .build/DerivedData -resultBundlePath .build/ui-gate.xcresult -parallel-testing-enabled YES -parallel-testing-worker-count 3 -maximum-concurrent-test-simulator-destinations 1 -retry-tests-on-failure -test-iterations 2 -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates` | . |
| framework-check | test | `python3 .github/testflight/check_call_frameworks.py .build/DerivedData/Build/Products/Debug-iphonesimulator/Msgr.app` | . |
| extension-check | test | `make extension-check` | . |

Run all nine phases from the repository root in the declared order, through the delivery engine's committed-plan runner and test-lifecycle admission. Stop at the first failure. A non-zero exit is the verdict; report it rather than working around it.

`make gate` runs the same required checks. The lane plan groups the build and checks before test execution and records each phase separately:

- `gate-checks` runs `swiftlint lint --strict`, its custom-rule selftest (`scripts/lint-selftest.sh`), `swiftformat --lint .`, and the generated Info.plist checks for ATS/HTTPS, supported orientations, and build-version metadata.
- `test` runs the package XCTest targets with coverage enabled. `coverage-check` validates the coverage floors and the coverage checker's selftest.
- `uitest-prepare` regenerates the project and removes the previous app bundle, package products, and result bundle while retaining other incremental build data. `uitest-build` compiles the complete native test bundle; `uitest` executes the app-hosted `MsgrAppTests` and mandatory smoke plus changed-feature `MsgrUITests` without rebuilding, using the same workspace, scheme, destination, and derived data.
- `framework-check` validates the required call frameworks in the built app.
- `extension-check` checks the Notification Service Extension is embedded in that same simulator app. `make gate`'s Release `archive-check` is NOT a lane phase: the nightly TestFlight workflow's `archive-check` job runs it.

**Narrow lane gate (hosted CI).** GitHub-hosted CI is the merge authority and runs the unit work whole, and NO UI suite (`.github/workflows/claude-quality-gate.yml`: `package` + `app-build`; there is no UI nightly). The plan therefore declares `focus` on `test` (the lane runs only the ticket's changed test classes, `--filter=<Target>.<Class>`), `suite: "ui"` + `paths` on `uitest`, and a `dependencies` map; the lane defers `test`, `coverage-check`, `framework-check` and `extension-check` to CI, and runs `uitest` (with `uitest-prepare` / `uitest-build`) only when the staged change touches its UI `paths`. `make gate` still runs everything.

**When the UI phase runs, never drop or report it skipped.** UI ticket criteria require the app-hosted and XCUITest evidence. An unavailable simulator or runtime is a failed gate, not a skip. The committed policy derives the selection from the merge-base against `origin/main` plus working changes; shared or unknown impact and missing history run the full suite. Explicit ticket acceptance proofs remain required. `make ui-full` runs the unfiltered suite for release and final verification. The selection receipt records its reason, command, SHA and exit status.

swiftlint and swiftformat are installed on the lane host. If a tool is genuinely unavailable, report that step SKIPPED, never passed. A UI phase the gate runs is never skipped.

Report PASS or FAIL, the first failing phase, and the exact error lines (file:line). Do not fix anything inside this skill; hand failures back to the owning agent (core-model-specialist, design-tokens-specialist, app-shell-specialist, build-gate-specialist).
