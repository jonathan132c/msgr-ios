# MSGR-17.1-IOS: nightly repair evidence

- `format-proof.txt`: the failed nightly (run 40073929545 at `2eb6c81`, the format leg only, at
  `MsgrAppDelegate.swift:47`). The same SwiftFormat 0.63.1 lint fails on the fork-point file and passes on the
  repair. The version-independent `scripts/ci/format-portability.py` assertion also fails on the fork-point code
  and passes on the repaired tree.
- `ui-selection-gate.json`: the producer receipt of the lane gate's UI leg for the first repair round. The
  change touches `Sources/MsgrAppShell/`, which no UI policy feature maps, so `ui-tests.py` escalated the
  focused request to `"mode": "full"` (`unmapped-or-shared`). That run had no selectors over the 165-test
  inventory and finished `complete: true, exitCode: 0`. Because that receipt shows `dirty: true` with head
  `2eb6c81`, it is not a receipt for a repair commit. The commit's own gate rewrites `.build/ui-selection.json`;
  `scripts/**`, `Makefile` and `Sources/MsgrAppShell/` are still unmapped, so that run is full as well.
  MSGR-11.54-IOS removed the receipt's `command` array (a review nit on PR #66): it held the lane host's
  absolute paths and a simulator UDID. The fields above are unchanged; it was an `xcodebuild
  test-without-building` of the `Msgr` scheme on one simulator, with no parallel testing.

- Delegate repair = upstream main's bytes. `main` moved on after the fork point: MSGR-11.51-IOS (`4caa715`)
  rewrote the same `userNotificationCenter(_:didReceive:)` guard (bind `userInfo` first, no continuation line),
  and the scheduled nightly at `4caa715` (run 40172656754, 2026-10-25) concluded `success`. This branch's
  `MsgrAppDelegate.swift` is byte-identical to `4caa715`'s, so the merge is clean. Re-checked on 2026-10-25 with
  the runner's SwiftFormat 0.63.1: `swiftformat --lint` on both repaired sources reports 0/2, `make
  format-portability` passes, the scanner exits 1 on the pre-fix fixture, and `make uitest-build` compiles.
  What this branch adds on top is the version-independent regression assertion (`format-portability`) and the
  `TabBarIdentifiers.swift` fix, which removes the same shape there.

- Nightly configuration: `make nightly-check` (`.github/testflight/test_ui_nightly.py`, in `make gate-checks` and
  CI's `release-config` job) asserts the checked-in schedule, dispatch trigger, full-mode gate call and receipt
  upload, and proves each assertion goes red on a mutated copy.

Not producible from a worktree: the nightly canary at the repair commit and GitHub's enabled state. Both stay
PENDING in `docs/manual-tests.md` ("MSGR-17.1-IOS — AC2"); its evidence lands in `canary-<run-id>/` here.
