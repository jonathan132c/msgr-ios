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
| uitest | test | `python3 scripts/ci/ui-tests.py --mode focused -- xcodebuild test-without-building -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination 'platform=iOS Simulator,name=iPhone 15,OS=17.5' -derivedDataPath .build/DerivedData -resultBundlePath .build/ui-gate.xcresult -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates` | . |
| framework-check | test | `python3 .github/testflight/check_call_frameworks.py .build/DerivedData/Build/Products/Debug-iphonesimulator/Msgr.app` | . |

Run all eight phases from the repository root in the declared order, through the delivery engine's committed-plan runner and test-lifecycle admission. Stop at the first failure. A non-zero exit is the verdict; report it rather than working around it.

`make gate` runs the same required checks. The lane plan groups the build and checks before test execution and records each phase separately:

- `gate-checks` installs and verifies pinned SwiftFormat 0.64.0, tests installer/gate wiring, then runs `swiftlint lint --strict`, its custom-rule selftest (`scripts/lint-selftest.sh`), the repository-local formatter with `--lint .`, and the generated Info.plist checks for ATS/HTTPS, supported orientations, and build-version metadata.
- `test` runs the package XCTest targets with coverage enabled. `coverage-check` validates the coverage floors and the coverage checker's selftest.
- `uitest-prepare` regenerates the project and removes the previous app bundle, package products, and result bundle while retaining other incremental build data. `uitest-build` compiles the complete native test bundle; `uitest` executes the app-hosted `MsgrAppTests` and mandatory smoke plus changed-feature `MsgrUITests` without rebuilding, using the same workspace, scheme, destination, and derived data.
- `framework-check` validates the required call frameworks in the built app.

**Never drop or report the UI phase skipped.** UI ticket criteria require the app-hosted and XCUITest evidence. An unavailable simulator or runtime is a failed gate, not a skip. The committed policy derives the selection from the merge-base against `origin/main` plus working changes; shared or unknown impact and missing history run the full suite. Explicit ticket acceptance proofs remain required. `make ui-full` runs the unfiltered suite for nightly, release, and final verification. The selection receipt records its reason, command, SHA and exit status.

SwiftFormat is installed through `make setup-swiftformat` and invoked from the verified repository-local path. Installation or lint failure fails the phase; never report the formatter skipped. SwiftLint retains its existing local policy: if genuinely unavailable, report that step SKIPPED, never passed. UI tests are never skipped.

Report PASS or FAIL, the first failing phase, and the exact error lines (file:line). Do not fix anything inside this skill; hand failures back to the owning agent (core-model-specialist, design-tokens-specialist, app-shell-specialist, build-gate-specialist).
