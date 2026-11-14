#!/usr/bin/env bash
# MSGR-24.2-IOS: measures the app process's log line rate over the same UI suites, before or after the launch
# mitigation, and which subsystem / library produced it.
#
#   bash scripts/log-volume-evidence.sh before   # on the tree without the mitigation
#   bash scripts/log-volume-evidence.sh after    # on the tree with it
#
# Each run builds the UI tests (`make uitest-build`; SKIP_BUILD=1 reuses the last build), boots the simulator, starts
# `log stream --style ndjson --level debug --predicate 'process == "Msgr"'` inside it, runs ONLY the large-tree suites
# (the 84-row `-msgr-ui-test-scroll` / mixed fixtures) with no retries and no parallel clones, stops the stream and
# hands the capture to scripts/log_volume_evidence.py, which writes docs/evidence/msgr-24-2-ios/<phase>.json (and
# summary.txt once both phases exist) and copies any Msgr crash report written during the run to $OUT/crash-reports.
#
# The suites are selected here, not through `make uitest-run`: its runner (scripts/ci/ui-tests.py) refuses
# caller-supplied selectors. Raw captures, crash reports and the result bundle stay in .build/log-volume-evidence
# (gitignored); the committed evidence records only each crash report's name and what it names.
# Simulator: `make uitest`'s default (iPhone 15, iOS 17.5), or override SIMULATOR / IOS_VERSION.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

PHASE=${1:-}
case "$PHASE" in
    before | after) ;;
    *)
        echo "usage: bash scripts/log-volume-evidence.sh before|after" >&2
        exit 2
        ;;
esac
SIMULATOR=${SIMULATOR:-iPhone 15}
IOS_VERSION=${IOS_VERSION:-17.5}
SUITES=(MsgrUITests/ConversationScrollingUITests MsgrUITests/ConversationRelayoutUITests)
OUT=.build/log-volume-evidence/$PHASE
EVIDENCE=docs/evidence/msgr-24-2-ios
DERIVED_DATA=.build/DerivedData

UDID=$(python3 scripts/log_volume_evidence.py udid "$SIMULATOR" "$IOS_VERSION") || {
    echo "no $SIMULATOR simulator on iOS $IOS_VERSION" >&2
    exit 2
}
DESTINATION="platform=iOS Simulator,id=$UDID"
rm -rf "$OUT"
mkdir -p "$OUT" "$EVIDENCE"

if [ "${SKIP_BUILD:-0}" != 1 ]; then
    echo "== make uitest-build ($DESTINATION)"
    make uitest-build DESTINATION="$DESTINATION" >"$OUT/build.log" 2>&1 || {
        echo "uitest-build failed; see $OUT/build.log" >&2
        exit 1
    }
fi

xcrun simctl boot "$UDID" 2>/dev/null
xcrun simctl bootstatus "$UDID" -b >/dev/null || exit 1

xcrun simctl spawn "$UDID" log stream --style ndjson --level debug --predicate 'process == "Msgr"' \
    >"$OUT/log.ndjson" 2>"$OUT/log-stream.err" &
STREAM=$!
# The stream prints its "Filtering the log data" header once it is attached: wait on that, bounded.
for _ in $(seq 1 300); do
    [ -s "$OUT/log.ndjson" ] && break
    kill -0 "$STREAM" 2>/dev/null || break
    sleep 0.1
done
if ! [ -s "$OUT/log.ndjson" ]; then
    echo "log stream never attached; see $OUT/log-stream.err" >&2
    kill "$STREAM" 2>/dev/null
    exit 1
fi

START=$(python3 -c 'import time; print(time.time())')
ONLY=()
for suite in "${SUITES[@]}"; do ONLY+=("-only-testing:$suite"); done
echo "== xcodebuild test-without-building ${SUITES[*]}"
xcodebuild test-without-building -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$OUT/ui.xcresult" -parallel-testing-enabled NO \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
    "${ONLY[@]}" >"$OUT/uitest.log" 2>&1
STATUS=$?
END=$(python3 -c 'import time; print(time.time())')
kill "$STREAM" 2>/dev/null
wait "$STREAM" 2>/dev/null

SUITE_ARGS=()
for suite in "${SUITES[@]}"; do SUITE_ARGS+=(--suite "$suite"); done
python3 scripts/log_volume_evidence.py record --phase "$PHASE" --capture "$OUT/log.ndjson" --start "$START" \
    --end "$END" --status "$STATUS" --evidence "$EVIDENCE" --xcresult "$OUT/ui.xcresult" \
    --crash-copy-dir "$OUT/crash-reports" "${SUITE_ARGS[@]}"
