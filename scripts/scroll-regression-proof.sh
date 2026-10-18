#!/bin/bash
# MSGR-4.12-IOS AC4: proves the keyboard scrolling regressions go RED on the pre-fix conversation screen and GREEN on
# this checkout, on the same simulator, and leaves both result bundles behind.
#
#   bash scripts/scroll-regression-proof.sh [BASE]
#
# BASE (default: the pre-fix main, a7c1a59) supplies the pre-fix screen. The pre-fix tree is this checkout with the
# conversation screen's scroll code put back as it is at BASE (ConversationView.swift, ConversationStyle.swift; no
# ConversationScrollState / ConversationView+Scrolling and their unit tests). Everything the tests NEED stays as it is
# here: the UI tests, the `-msgr-ui-test-scroll` fixture and the composer bar's accessibility identifier — test
# instrumentation, not scroll behavior.
#
# Writes under .build/scroll-proof/ (gitignored): prefix.xcresult, fixed.xcresult, {prefix,fixed}-tests.json
# (`xcresulttool get test-results tests`), the two xcodebuild logs and summary.txt, all recreated on every run.
# packages/ is the pre-fix tree's package cache and is kept across runs (SwiftPM re-fetches a package whose pinned
# revision changed; delete the directory to start clean). Exit 0 only when every regression test FAILED (as a test,
# not a build error) pre-fix and PASSED with the fix.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${1:-a7c1a599e9e049323e333c0c69f7ee476b8160b6}"
OUT="$ROOT/.build/scroll-proof"
SIMULATOR="${SIMULATOR:-iPhone 15}"
IOS_VERSION="${IOS_VERSION:-17.5}"
DESTINATION="${DESTINATION:-platform=iOS Simulator,name=$SIMULATOR,OS=$IOS_VERSION}"
CLASS="MsgrUITests/ConversationScrollingUITests"
TESTS=(
    testKeyboardTransitionsWhileReadingHistoryKeepTheReferenceMessage
    testKeyboardTransitionsAtTheOldestMessagesKeepTheReferenceMessage
    testDraftGrowthAndARepliesWhileReadingHistoryKeepTheReferenceMessage
)
ONLY=()
for test in "${TESTS[@]}"; do ONLY+=("-only-testing:$CLASS/$test"); done

# Clear only this run's artifacts: packages/ (the default package cache) survives so the pinned packages are
# fetched once, not on every run. rm -f ignores an unmatched glob, which stays a literal path.
rm -rf "$OUT/prefix" "$OUT/derived-prefix" "$OUT"/*.xcresult "$OUT"/*-tests.json "$OUT"/*-xcodebuild.log \
    "$OUT"/*.exit "$OUT/summary.txt"
mkdir -p "$OUT/prefix" "$OUT/packages"

# The pre-fix tree: tracked + staged + untracked (not ignored) files of this checkout, then BASE's scroll code.
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$OUT/prefix"
for file in Sources/MsgrConversationFeature/ConversationView.swift Sources/MsgrConversationFeature/ConversationStyle.swift; do
    git -C "$ROOT" show "$BASE:$file" >"$OUT/prefix/$file"
done
rm -f "$OUT/prefix/Sources/MsgrConversationFeature/ConversationScrollState.swift" \
    "$OUT/prefix/Sources/MsgrConversationFeature/ConversationView+Scrolling.swift" \
    "$OUT/prefix/Tests/MsgrConversationFeatureTests/ConversationScrollStateTests.swift"

run() { # <tree> <name> [extra xcodebuild arguments]
    local tree=$1 name=$2
    shift 2
    (cd "$tree" && xcodegen generate --quiet)
    set +e
    xcodebuild test -project "$tree/Msgr.xcodeproj" -scheme Msgr -destination "$DESTINATION" "$@" \
        -resultBundlePath "$OUT/$name.xcresult" "${ONLY[@]}" >"$OUT/$name-xcodebuild.log" 2>&1
    local status=$?
    set -e
    echo "$status" >"$OUT/$name.exit"
    if [ -d "$OUT/$name.xcresult" ]; then
        xcrun xcresulttool get test-results tests --path "$OUT/$name.xcresult" >"$OUT/$name-tests.json"
    else
        echo '{}' >"$OUT/$name-tests.json"
    fi
}

# The pre-fix copy builds in its own derived data. Its package cache defaults to $OUT/packages, which persists
# between runs; PACKAGES optionally points it at an existing SourcePackages directory instead (e.g. this checkout's
# DerivedData/…/SourcePackages) so even the first run does not fetch the pinned packages.
run "$OUT/prefix" prefix -derivedDataPath "$OUT/derived-prefix" -clonedSourcePackagesDirPath "${PACKAGES:-$OUT/packages}"
run "$ROOT" fixed

python3 - "$OUT" "${TESTS[@]}" <<'PY'
import json, sys
out, tests = sys.argv[1], sys.argv[2:]

def results(name):
    found = {}
    def walk(node):
        if node.get("nodeType") == "Test Case":
            found[node.get("name", "").rstrip("()")] = (node.get("result"), [
                child.get("name", "") for child in node.get("children", []) if child.get("nodeType") == "Failure Message"
            ])
        for child in node.get("children", []):
            walk(child)
    for node in json.load(open(f"{out}/{name}-tests.json")).get("testNodes", []):
        walk(node)
    return found

prefix, fixed = results("prefix"), results("fixed")
ok = True
lines = []
for test in tests:
    red, red_msgs = prefix.get(test, ("missing", []))
    green, green_msgs = fixed.get(test, ("missing", []))
    lines.append(f"{test}: pre-fix {red}, fixed {green}")
    lines += [f"  pre-fix failure: {m}" for m in red_msgs[:3]]
    lines += [f"  fixed failure: {m}" for m in green_msgs[:3]]
    ok &= red == "Failed" and green == "Passed"
lines.append("PROOF " + ("HOLDS: red before the fix, green after" if ok else "DOES NOT HOLD"))
open(f"{out}/summary.txt", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if ok else 1)
PY
