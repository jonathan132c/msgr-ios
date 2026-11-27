#!/usr/bin/env bash
# MSGR-25.4-IOS: records execution evidence that the light theme follows the device appearance — the AC1 / AC2 UI
# tests (appearance overridden each way at launch, and toggled mid-session) and the AC3 light-mode walkthrough —
# RAN and passed, naming each test case, with the walkthrough's screenshots as the artifact.
#
#   1. `swift test --filter` the token / resolver / wiring suites (macOS, no simulator); per-test lines go to
#      docs/evidence/msgr-25-4-ios/swift-tests.txt.
#   2. `make uitest-build`, then ONLY AppearanceUITests + AppearanceWalkthroughUITests, with a result bundle; its
#      `xcresulttool get test-results tests` JSON goes to docs/evidence/msgr-25-4-ios/ui-tests.json, and every
#      `appearance-*` screenshot attachment is exported to docs/evidence/msgr-25-4-ios/screenshots/.
#   3. summary.txt: every REQUIRED test case with its result. The script exits 0 only when each one is present and
#      passed and the walkthrough's screenshots were exported — a required test that did not run is a failure.
#
# Run from the repo root (it cds there itself). Raw logs and the result bundle stay in .build/appearance-evidence
# (gitignored). Simulator: `make uitest`'s default, or override SIMULATOR / IOS_VERSION / DESTINATION.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

OUT=.build/appearance-evidence
EVIDENCE=docs/evidence/msgr-25-4-ios
SUITES='TokensAppearanceTests|AppearanceResolverTests|AppearanceWiringTests'
mkdir -p "$OUT" "$EVIDENCE"
rm -rf "$OUT/ui.xcresult" "$OUT/attachments" "$OUT/swift-test.log" "$OUT/uitest.log" "$EVIDENCE/screenshots"
mkdir -p "$EVIDENCE/screenshots"

SWIFT_REQUIRED=(
    "TokensAppearanceTests testBackgroundResolvesDifferentlyUnderLightAndDarkTraits"
    "TokensAppearanceTests testDarkAppearanceResolvesTheLegacyPalette"
    "TokensAppearanceTests testLightAppearanceResolvesTheLightPalette"
    "TokensAppearanceTests testAlwaysDarkTokensIgnoreTheAppearance"
    "TokensAppearanceTests testLightPaletteKeepsTextLegible"
    "AppearanceResolverTests testDefaultChoiceIsSystem"
    "AppearanceResolverTests testSystemFollowsTheDevice"
    "AppearanceWiringTests testLaunchStartsFromSystemAndFollowsTheDevice"
    "AppearanceWiringTests testAttachmentPickIsInstalledOnlyWhenAUITestLaunchAsksForIt"
)
UI_REQUIRED=(
    "AppearanceUITests/testFreshLaunchUnderLightSystemAppearanceRendersLight()"
    "AppearanceUITests/testFreshLaunchUnderDarkSystemAppearanceRendersDark()"
    "AppearanceUITests/testExistingStoreRelaunchedUnderLightSystemAppearanceRendersLight()"
    "AppearanceUITests/testMidSessionAppearanceToggleSwitchesThemeLive()"
    "AppearanceWalkthroughUITests/testLightModeWalkthroughShowsLightSurfaces()"
    "AppearanceWalkthroughUITests/testLightModeFolderMenuAndDeleteFolderShowLight()"
    "AppearanceWalkthroughUITests/testLightModeInAppBannerShowsLight()"
)
# AC3's surfaces, one screenshot each (plus Privacy and Disappearing messages, visited on the way).
SCREENS=(settings privacy chat-list new-message-sheet conversation attachment-menu attachment-preview contact-profile
    nickname-sheet block-confirmation disappearing-messages folder-chip-menu delete-folder in-app-banner)

echo "== swift test --filter '$SUITES'"
swift test --filter "$SUITES" >"$OUT/swift-test.log" 2>&1
swift_status=$?
grep -E "^Test Case '-\[[A-Za-z]+Tests\.[A-Za-z]+ [A-Za-z]+\]' (passed|failed)|^Executed [0-9]+ test" \
    "$OUT/swift-test.log" | sed -E 's/ \([0-9.]+ seconds\)\.?$//' >"$EVIDENCE/swift-tests.txt"
echo "swift test exit $swift_status" >>"$EVIDENCE/swift-tests.txt"

echo "== make uitest-build, then xcodebuild test-without-building (AppearanceUITests, AppearanceWalkthroughUITests)"
# `make uitest-run`'s runner (scripts/ci/ui-tests.py) owns the gate's selection and refuses caller selectors, so
# this producer builds through the Makefile and runs ONLY its own suites directly, like `make uitest-regressions`.
DESTINATION="${DESTINATION:-platform=iOS Simulator,name=${SIMULATOR:-iPhone 15},OS=${IOS_VERSION:-17.5}}"
make uitest-build DESTINATION="$DESTINATION" >"$OUT/uitest.log" 2>&1
ui_status=$?
if [ "$ui_status" -eq 0 ]; then
    xcodebuild test-without-building -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination "$DESTINATION" \
        -derivedDataPath .build/DerivedData -resultBundlePath "$OUT/ui.xcresult" \
        -only-testing:MsgrUITests/AppearanceUITests -only-testing:MsgrUITests/AppearanceWalkthroughUITests \
        -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
        >>"$OUT/uitest.log" 2>&1
    ui_status=$?
fi
if [ -d "$OUT/ui.xcresult" ]; then
    xcrun xcresulttool get test-results tests --path "$OUT/ui.xcresult" >"$EVIDENCE/ui-tests.json"
    xcrun xcresulttool export attachments --path "$OUT/ui.xcresult" --output-path "$OUT/attachments" \
        >"$OUT/attachments.log" 2>&1
else
    echo '{}' >"$EVIDENCE/ui-tests.json"
fi

python3 - "$EVIDENCE" "$OUT/attachments" "$swift_status" "$ui_status" "${#SWIFT_REQUIRED[@]}" \
    "${#UI_REQUIRED[@]}" "${SWIFT_REQUIRED[@]}" "${UI_REQUIRED[@]}" "${SCREENS[@]}" <<'PY'
import json
import os
import shutil
import sys

evidence, attachments, swift_status, ui_status = sys.argv[1:5]
swift_count, ui_count = int(sys.argv[5]), int(sys.argv[6])
rest = sys.argv[7:]
swift_required, ui_required, screens = rest[:swift_count], rest[swift_count:swift_count + ui_count], \
    rest[swift_count + ui_count:]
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


# The walkthrough's screenshots: xcresulttool's manifest names each exported file and its suggested name.
exported = {}
manifest_path = os.path.join(attachments, "manifest.json")
if os.path.exists(manifest_path):
    for test in json.load(open(manifest_path)):
        for item in test.get("attachments", []):
            name = item.get("suggestedHumanReadableName", "")
            for screen in screens:
                if name.startswith(f"appearance-light-{screen}") and screen not in exported:
                    target = f"{evidence}/screenshots/{screen}.png"
                    shutil.copyfile(os.path.join(attachments, item["exportedFileName"]), target)
                    exported[screen] = target

results = json.load(open(f"{evidence}/ui-tests.json"))
cases = {
    node["nodeIdentifier"]: node.get("result", "?")
    for root in results.get("testNodes", [])
    for node in nodes(root)
    if node.get("nodeType") == "Test Case"
}
devices = ", ".join(f"{d.get('deviceName')} iOS {d.get('osVersion')} ({d.get('osBuildNumber')})"
                    for d in results.get("devices", []))
lines = [f"swift test (macOS) exit {swift_status}; UI tests exit {ui_status}; simulator: {devices or 'none'}"]
ok = swift_status == "0" and ui_status == "0"
for case in swift_required:
    result = swift_result(case)
    ok &= result == "Passed"
    lines.append(f"swift test  {case.replace(' ', '/')}: {result}")
for case in ui_required:
    result = cases.get(case, "Did not run")
    ok &= result == "Passed"
    lines.append(f"simulator   {case}: {result}")
for screen in screens:
    found = screen in exported
    ok &= found
    lines.append(f"screenshot  {screen}: {exported.get(screen, 'MISSING')}")
lines.append("EVIDENCE HOLDS: every required test ran and passed" if ok else "EVIDENCE INCOMPLETE")
open(f"{evidence}/summary.txt", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if ok else 1)
PY
