#!/usr/bin/env bash
# MSGR-8.8-IOS: records execution evidence that call history's integration, log-capture and simulator UI tests RAN
# and passed, naming each test case — a green gate alone does not say which tests ran.
#
#   1. `swift test --filter <the call-history suites>` (macOS, no simulator): the production-lifecycle integration
#      tests (CallHistoryRecordingTests), the relaunch test, the log-capture test and the store / migration / model
#      suites. Its per-test lines go to docs/evidence/msgr-8-8-ios/swift-tests.txt.
#   2. `make uitest` limited to CallHistoryUITests + TabBarUITests, with a result bundle; its
#      `xcresulttool get test-results tests` JSON goes to docs/evidence/msgr-8-8-ios/ui-tests.json.
#   3. summary.txt: every REQUIRED test case with its result. The script exits 0 only when each one is present and
#      passed — a required test that did not run is a failure, never a silent pass.
#
# Raw logs and the result bundle stay in .build/call-history-evidence (gitignored). Simulator: `make uitest`'s
# default (iPhone 15, iOS 17.5), or override SIMULATOR / IOS_VERSION / DESTINATION like `make uitest`.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

OUT=.build/call-history-evidence
EVIDENCE=docs/evidence/msgr-8-8-ios
SUITES='CallHistoryRecordingTests|CallHistoryRelaunchTests|CallHistoryLogCaptureTests|CallHistoryModelTests'
SUITES="$SUITES|MessageStoreCallHistoryTests|MsgrMigrationCallHistoryTests"
mkdir -p "$OUT" "$EVIDENCE"
rm -rf "$OUT/ui.xcresult" "$OUT/swift-test.log" "$OUT/uitest.log"

# The cases each acceptance criterion rests on; every one must have run and passed.
SWIFT_REQUIRED=(
    "CallHistoryRecordingTests testStaleOfferInsertsExactlyOneMissedRow"
    "CallHistoryRecordingTests testHangupWhileRingingIsOneMissedRowAndTheTrailingEndedNeverOverwritesIt"
    "CallHistoryRecordingTests testAnIncomingCallUnansweredUntilTheCallersTimerExpiredIsOneMissedRow"
    "CallHistoryRecordingTests testReplayedCallIdCreatesNoDuplicateAnywhere"
    "CallHistoryRecordingTests testAnOutgoingCallWhoseRingTimerExpiredIsUnanswered"
    "CallHistoryRecordingTests testAnOutgoingCallEndedBeforeItConnectedIsUnanswered"
    "CallHistoryRecordingTests testACompletedCallRetainsPeerDirectionTimestampsAndOutcomeWithoutSDPOrICE"
    "CallHistoryRelaunchTests testACompletedAndAMissedCallStillDisplayAfterRelaunch"
    "CallHistoryLogCaptureTests testACompletedCallAndTheCallsTabLogNoSDPICEOrKeyMaterial"
)
UI_REQUIRED=(
    "CallHistoryUITests/testMissedVoiceAndVideoRowsOnTheCallsTabWithTheTrustedName()"
    "CallHistoryUITests/testACompletedCallRowShowsPeerDirectionDurationAndTime()"
    "CallHistoryUITests/testMissedRowsInTheConversationNameThePeer()"
    "CallHistoryUITests/testAPlacedAndEndedCallAppearsOnTheCallsTab()"
    "CallHistoryUITests/testTheCallsTabWithoutHistoryShowsItsEmptyState()"
    "TabBarUITests/testChatsIsSelectedAtLaunchAndEachTabShowsItsTitle()"
)

echo "== swift test --filter '$SUITES'"
swift test --filter "$SUITES" >"$OUT/swift-test.log" 2>&1
swift_status=$?
grep -E "^Test Case '-\[[A-Za-z]+Tests\.[A-Za-z]+ [A-Za-z]+\]' (passed|failed)|^Executed [0-9]+ test" \
    "$OUT/swift-test.log" | sed -E 's/ \([0-9.]+ seconds\)\.?$//' >"$EVIDENCE/swift-tests.txt"
echo "swift test exit $swift_status" >>"$EVIDENCE/swift-tests.txt"

echo "== make uitest (CallHistoryUITests, TabBarUITests)"
make uitest UITEST_ARGS="-resultBundlePath $OUT/ui.xcresult \
-only-testing:MsgrUITests/CallHistoryUITests -only-testing:MsgrUITests/TabBarUITests" >"$OUT/uitest.log" 2>&1
ui_status=$?
if [ -d "$OUT/ui.xcresult" ]; then
    xcrun xcresulttool get test-results tests --path "$OUT/ui.xcresult" >"$EVIDENCE/ui-tests.json"
else
    echo '{}' >"$EVIDENCE/ui-tests.json"
fi

python3 - "$EVIDENCE" "$swift_status" "$ui_status" "${#SWIFT_REQUIRED[@]}" "${SWIFT_REQUIRED[@]}" \
    "${UI_REQUIRED[@]}" <<'PY'
import json
import sys

evidence, swift_status, ui_status, count = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
swift_required, ui_required = sys.argv[5:5 + count], sys.argv[5 + count:]
swift_lines = open(f"{evidence}/swift-tests.txt").read().splitlines()


def swift_result(case):
    suite, name = case.split(" ")
    for line in swift_lines:
        if line.startswith("Test Case '-[") and f".{suite} {name}]'" in line:
            return "Passed" if line.endswith("passed") else "Failed"
    return "Did not run"


def nodes(node):
    yield node
    for child in node.get("children", []):
        yield from nodes(child)


results = json.load(open(f"{evidence}/ui-tests.json"))
cases = {
    node["nodeIdentifier"]: node.get("result", "?")
    for root in results.get("testNodes", [])
    for node in nodes(root)
    if node.get("nodeType") == "Test Case"
}
devices = ", ".join(f"{d.get('deviceName')} iOS {d.get('osVersion')} ({d.get('osBuildNumber')})"
                    for d in results.get("devices", []))
lines = [f"swift test (macOS) exit {swift_status}; make uitest exit {ui_status}; simulator: {devices or 'none'}"]
ok = swift_status == "0" and ui_status == "0"
for case in swift_required:
    result = swift_result(case)
    ok &= result == "Passed"
    lines.append(f"swift test  {case.replace(' ', '/')}: {result}")
for case in ui_required:
    result = cases.get(case, "Did not run")
    ok &= result == "Passed"
    lines.append(f"simulator   {case}: {result}")
lines.append("EVIDENCE HOLDS: every required test ran and passed" if ok else "EVIDENCE INCOMPLETE")
open(f"{evidence}/summary.txt", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if ok else 1)
PY
