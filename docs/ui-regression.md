# UI regression cadence

The normal gate uses mandatory smoke/native contracts and tests covering changed
features. The comparison base is the merge-base against origin/main (or the PR
base SHA), including local changes. Policy rules are ordered: specific files first,
then broader module fallbacks. Shared, unmapped, renamed/deleted changes and missing
history run the full suite. Explicit ticket acceptance proofs remain required.

Since 2026-11-27 CI is UNIT ONLY: no workflow (PR, push, nightly or manual) runs the UI
suite, and the scheduled full UI nightly was removed (.github/testflight/test_ci_unit_only.py).
The UI suite runs only locally — the lane's narrow gate when a change touches the `uitest`
phase's UI `paths` in .claude/gate-plan.json, and `make uitest` / `make ui-full` by hand
(`ui-full` for release and final verification). Since MSGR-17.9-IOS
the nightly TestFlight workflow runs no UI tests; it uploads only a commit whose quality gate
run (push or dispatch) passed, which ran the unit suite (docs/testflight-releases.md). A receipt records
mode, selection reason, exact command, merge base, commit, dirty tree and exit code;
CI also records its workflow run and attempt. Incomplete receipts never prove a pass.

## One launch helper (MSGR-24.2-IOS)

Every UI test launches msgr through `UITests/MsgrUITests/MsgrLaunch.swift` — `MsgrLaunch.app(arguments:environment:)`
to build and launch, `MsgrLaunch.relaunch(_:)` after a `terminate()`. The helper lays `OS_ACTIVITY_MODE=disable`
over every launch environment: XCTAutomationSupport's in-process logging (element attributes, query snapshots,
accessibility signposts) otherwise drives the app process into the unified-logging quarantine
(`__LIBTRACE_CLIENT_QUARANTINED_DUE_TO_HIGH_LOGGING_VOLUME__`), whose fault callback crashed the app 7 to 25 s into a
run. It is a launch-environment change only: Debug and Release behaviour outside a UI test is unchanged.

`make gate-checks` runs `scripts/ci/no-direct-launch.py` (with `--self-test` over `scripts/ci/fixtures/no-direct-launch`),
which fails on any `XCUIApplication(` or `.launch()` in UITests/ outside the helper (a system app built by its
`com.apple.` bundle identifier, and a suite's own `Self.launch(...)` wrapper, are allowed). `LaunchConfigurationTests`
(in the policy's `always` list) reads the helper's configuration to pin the mitigation. The before/after log volume
is `bash scripts/log-volume-evidence.sh before|after`, recorded in `docs/evidence/msgr-24-2-ios`.

The queries are narrowed too. The scrolling, relayout, spacing and message-motion regressions poll the 84-row
fixtures many times a second, and each poll used to take `app.snapshot()` — the whole tree, keyboard keys and chrome
included — which is exactly the per-element serialization and query matching XCTAutomationSupport logs. They now read
through `UITests/MsgrUITests/ConversationTree.swift`: one snapshot of the message list's own subtree
(`conversation-messages`, which holds every bubble, system row, body and the typing row) plus scoped reads of the
composer bar, the Back button, the keyboard and the app frame. Whole-tree snapshots remain only where one assertion
needs the whole tree once (the typing row's "exposed only once" check) or a failure's teardown evidence
(`RelayoutReachFailure`), never in a polling loop.

## Generated sources

The generated runner and policy come from gantry tools/ui-regression. Update those
canonical sources and run rollout.py rather than hand-editing the generated copies.
