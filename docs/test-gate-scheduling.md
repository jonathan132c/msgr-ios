# Test gate scheduling

The committed `.claude/gate-plan.json` is the delivery lane inventory. It runs
every leg of `make gate` except the Release `archive-check` (the nightly TestFlight
workflow's `archive-check` job runs that) while supervising compilation separately from simulator execution.
The fixed inventory runs the full suite on iPhone 15 / iOS 17.5 with workspace-local
DerivedData and a result bundle. Manual Makefile invocations still accept DESTINATION,
DERIVED_DATA and UITEST_RESULT overrides.

The phases are Swift build; optional lint and format checks plus mandatory lint selftest
and plist validation; generated-project and stale-product/result cleanup; Xcode
build-for-testing; Swift tests with coverage; coverage floor and selftest; all app-hosted
and UI tests via test-without-building; embedded call-framework validation; and the simulator app's extension-embedding check.

Cleanup happens before compilation. Native build and execution use the same workspace,
scheme, destination and DerivedData. The UI phase disables internal parallelism and package
updates. Its direct native command allows gantry to reserve one UI slot, leaving build
capacity available to disjoint worktrees. Opaque preparation and coverage helpers retain
conservative reservations. The framework check always follows successful UI execution.

Run `python3 scripts/ci/test_gate_plan.py` to check the inventory against the actual Makefile
commands. A complete local gate remains required before shipping; targeted tests run during edits.
