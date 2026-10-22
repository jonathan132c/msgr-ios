#!/bin/bash
# MSGR-4.13-IOS AC4: runs the relayout UI regressions on the pre-fix conversation screen and on this checkout, on the
# same simulator, and leaves both result bundles behind (docs/msgr-4-13-ios-scroll-proof.md).
#
#   bash scripts/overscroll-regression-proof.sh [BASE]
#
# BASE (default: cb2e9aa, the main this work branched from) supplies the pre-fix code. The pre-fix tree is this
# checkout with ONLY the files the fix changed put back as they are at BASE (FIX_FILES: the scroll state's release and
# the drag probe's measure; MOVED_FILES, files that exist only with the fix, removed). Everything the tests NEED
# stays as it is here: the UI tests, the `-msgr-ui-test-scroll mixed` fixture (ConversationFixture+MixedHistory and
# UITestConversationMessaging's events) — test instrumentation, not rendering behavior.
#
# Writes under .build/overscroll-proof/ (gitignored): prefix.xcresult, fixed.xcresult, {prefix,fixed}-tests.json
# (`xcresulttool get test-results tests`), the two xcodebuild logs and summary.txt. Exit 0 only when at least one
# regression test FAILED (as a test, not a build error) pre-fix and every regression test PASSED with the fix.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${1:-cb2e9aa}"
OUT="$ROOT/.build/overscroll-proof"
# iOS 18+: the defect is on the ScrollPosition path (iOS 17's proxy re-pin to an unlaid-out sentinel does nothing).
SIMULATOR="${SIMULATOR:-iPhone 16}"
IOS_VERSION="${IOS_VERSION:-18.5}"
DESTINATION="${DESTINATION:-platform=iOS Simulator,name=$SIMULATOR,OS=$IOS_VERSION}"
CLASS="MsgrUITests/ConversationRelayoutUITests"
TESTS=(
    testRepeatedOverscrollAtBothEndsAndReversalsLeaveMessagesDrawnAndReachable
    testTypingStatusAndAttachmentChangesDuringScrollingKeepEveryRowReachableOnce
    testNavigatingAwayAndBackAfterScrollingAndAKeyboardDismissalShowsMessages
)
# The fix's files, space-separated (restored from BASE in the pre-fix tree), and files that only exist with the fix
# (removed there: the release's unit tests call the fixed API). Override either from the environment.
DEFAULT_FIX="Sources/MsgrConversationFeature/ConversationScrollState.swift"
DEFAULT_FIX="$DEFAULT_FIX Sources/MsgrConversationFeature/ConversationView+Scrolling.swift"
DEFAULT_ADDED="Tests/MsgrConversationFeatureTests/ConversationScrollStateReleaseTests.swift"
read -r -a FIX_FILES <<<"${FIX_FILES:-$DEFAULT_FIX}"
read -r -a MOVED_FILES <<<"${MOVED_FILES:-$DEFAULT_ADDED}"
ONLY=()
for test in "${TESTS[@]}"; do ONLY+=("-only-testing:$CLASS/$test"); done

rm -rf "$OUT"
mkdir -p "$OUT/prefix" "$OUT/packages"

# The pre-fix tree: tracked + staged + untracked (not ignored) files of this checkout, then BASE's version of the fix.
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$OUT/prefix"
# (`${a[@]+...}`: an empty array is "unbound" under set -u in macOS's bash 3.2.)
for file in ${FIX_FILES[@]+"${FIX_FILES[@]}"}; do
    git -C "$ROOT" show "$BASE:$file" >"$OUT/prefix/$file"
done
for file in ${MOVED_FILES[@]+"${MOVED_FILES[@]}"}; do
    rm -f "$OUT/prefix/$file"
done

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

# The pre-fix copy builds in its own derived data; PACKAGES (an existing SourcePackages directory) saves re-fetching.
run "$OUT/prefix" prefix -derivedDataPath "$OUT/derived-prefix" -clonedSourcePackagesDirPath "${PACKAGES:-$OUT/packages}"
run "$ROOT" fixed -derivedDataPath "$OUT/derived-fixed" -clonedSourcePackagesDirPath "${PACKAGES:-$OUT/packages}"

python3 - "$OUT" "$DESTINATION" "${TESTS[@]}" <<'PY'
import json, sys
out, destination, tests = sys.argv[1], sys.argv[2], sys.argv[3:]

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
red = False
green = True
lines = [f"destination: {destination}"]
for test in tests:
    before, before_msgs = prefix.get(test, ("missing", []))
    after, after_msgs = fixed.get(test, ("missing", []))
    lines.append(f"{test}: pre-fix {before}, fixed {after}")
    lines += [f"  pre-fix failure: {m}" for m in before_msgs[:3]]
    lines += [f"  fixed failure: {m}" for m in after_msgs[:3]]
    red |= before == "Failed"
    green &= after == "Passed"
ok = red and green
lines.append("PROOF " + ("HOLDS: red before the fix, green after" if ok else "DOES NOT HOLD"))
open(f"{out}/summary.txt", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if ok else 1)
PY
