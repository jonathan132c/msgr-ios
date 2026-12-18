#!/bin/bash
# MSGR-33.7-IOS: pre-fix red proof — each guarantee of the screenshot warning dot is pinned by a named suite, so
# reverting it turns that suite red.
#
#   bash scripts/screenshot-dot-red-proof.sh
#
# A copy of this checkout (tracked + untracked, not ignored) under .build/screenshot-dot-red-proof/ gets ONE named
# mutation at a time — never this checkout's sources. Every replacement must match exactly once, so a drifted source
# fails loudly instead of silently testing an unmutated tree. Under each mutation the named suites are built and run
# and must FAIL as tests (a build failure stops the proof). Then every named suite runs on this checkout and must PASS.
# Writes docs/evidence/msgr-33-7-ios/red-proof.json; swift test output stays under .build/. Exit 0 only when every
# expected outcome held. Run it through the lane's lifecycle wrapper.
#
# The UI leg (ScreenshotWarningDotUITests with the overlay disabled must fail) needs a simulator build and is a separate
# device run: apply the M4 mutation to a tree copy, `make uitest-prepare`, then `xcodebuild test` with
# `-only-testing:MsgrUITests/ScreenshotWarningDotUITests` and keep its xcresult beside red-proof.json.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/screenshot-dot-red-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-33-7-ios"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"

python3 - "$ROOT" "$COPY" "$WORK" "$EVIDENCE/red-proof.json" <<'PY'
import hashlib, json, re, shutil, subprocess, sys
from pathlib import Path

root, copy, work, out = (Path(p) for p in sys.argv[1:5])
WIRING = "Sources/MsgrAppShell/ProfileWiring.swift"
MANAGER = "Sources/MsgrProtocol/ProfileManager+Flags.swift"
REFRESHER = "Sources/MsgrProtocol/ProfileRefresher.swift"
CIPHER = "Sources/MsgrProtocol/ProfileCipher+Flags.swift"
DOT = "Sources/MsgrDesign/MsgrScreenshotWarningDot.swift"
PRIVACY = "Sources/MsgrSettingsFeature/PrivacySettingsModel.swift"
HUB = "MsgrAppShellTests.ProfileHubFlagRoleTests"
MANAGER_SUITE = "MsgrProtocolTests.ProfileManagerFlagsTests"
REFRESH_SUITE = "MsgrProtocolTests.ProfileRefresherFlagsTests"
VECTOR_SUITE = "MsgrProtocolTests.ProfileCipherVectorTests"
DOT_SUITE = "MsgrConversationFeatureTests.ScreenshotWarningDotRenderTests"
PRIVACY_SUITE = "MsgrSettingsFeatureTests.PrivacySettingsScreenshotFlagTests"
MUTATIONS = [
    # M1: the role ignores the device id, so a linked iPad publishes too.
    ("role ignores the device id", WIRING, "guard credential.deviceId == 1 else { return .linked }",
     "guard credential.deviceId >= 0 else { return .linked }", [HUB]),
    # M1b: the manager sends a flag whatever its role.
    ("a linked manager still seals a flag", MANAGER,
     "guard case let .primary(read) = flags, let allowed = try? read(), let sealed = try? ProfileCipher.sealFlags(",
     "let read: @Sendable () throws -> Bool = { true }\n"
     "        guard let allowed = try? read(), let sealed = try? ProfileCipher.sealFlags(",
     [MANAGER_SUITE]),
    # M2: the flag is the Block screenshots setting itself, not its negation.
    ("flag not inverted", WIRING, "return .primary { try !(preferences.read().blockScreenshots) }",
     "return .primary { try preferences.read().blockScreenshots }", [HUB]),
    # M3: an absent flagsCiphertext stores "allowed".
    ("absent flag stores true", REFRESHER,
     ".flatMap { ProfileCipher.openFlags($0, profileKey: key) }?.screenshotsAllowed == true",
     ".flatMap { ProfileCipher.openFlags($0, profileKey: key) }?.screenshotsAllowed != false", [REFRESH_SUITE]),
    # M3b: an unreadable flags string opens to "allowed".
    ("openFlags returns allowed on failure", CIPHER,
     "        ) else { return nil }\n        while plaintext.last == 0 {",
     "        ) else { return ProfileFlags(screenshotsAllowed: true) }\n        while plaintext.last == 0 {",
     [VECTOR_SUITE, REFRESH_SUITE]),
    # M4: the dot is drawn whatever the flag.
    ("dot drawn regardless of the flag", DOT, "            if shows {", "            if true {", [DOT_SUITE]),
    # M5: the dot sits at the bottom-trailing corner.
    ("overlay anchored bottom-trailing", DOT, "overlay(alignment: .topLeading)",
     "overlay(alignment: .bottomTrailing)", [DOT_SUITE]),
    # M6: a stored Block screenshots change never reaches the publish seam.
    ("setBlockScreenshots skips the seam", PRIVACY, "screenshotFlag?.publish()", "_ = screenshotFlag",
     [PRIVACY_SUITE]),
]
FILTERS = sorted({suite for m in MUTATIONS for suite in m[4]})


def sh(cwd, argv, log):
    with open(log, "w") as handle:
        return subprocess.run(argv, cwd=cwd, stdout=handle, stderr=subprocess.STDOUT).returncode


def cases(log):
    text = Path(log).read_text(errors="replace")
    return {"failed": sorted(set(re.findall(r"Test Case '-\[\S+ (test\w+)\]' failed", text))),
            "passedCount": len(re.findall(r"Test Case '-\[\S+ test\w+\]' passed", text))}


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


runs, ok = [], True
for index, (title, rel, old, new, suites) in enumerate(MUTATIONS):
    target = copy / rel
    original = (root / rel).read_text()
    if original.count(old) != 1:
        sys.exit(f"mutation '{title}': expected exactly one match in {rel}")
    target.write_text(original.replace(old, new))
    build = work / f"mutation-{index}-build.log"
    if sh(copy, ["swift", "build", "--build-tests"], build) != 0:
        sys.exit(f"mutation '{title}': the tests did not build (see {build})")
    log = work / f"mutation-{index}.log"
    filters = [argument for suite in suites for argument in ("--filter", suite)]
    status = sh(copy, ["swift", "test", "--skip-build", *filters], log)
    result = cases(log)
    red = status != 0 and bool(result["failed"])
    ok &= red
    runs.append({"mutation": title, "file": rel, "suites": suites, "exit": status, "failedTests": result["failed"],
                 "expected": "red", "holds": red})
    shutil.copyfile(root / rel, target)
    print(f"{'ok  ' if red else 'FAIL'} red under '{title}': {suites} exit {status} {result['failed']}")

green = []
for suite in FILTERS:
    log = work / f"fixed-{suite}.log"
    status = sh(root, ["swift", "test", "--filter", suite], log)
    result = cases(log)
    holds = status == 0 and not result["failed"] and result["passedCount"] > 0
    ok &= holds
    green.append({"suite": suite, "exit": status, "passed": result["passedCount"], "expected": "green", "holds": holds})
    print(f"{'ok  ' if holds else 'FAIL'} green on the real tree: {suite} exit {status}")

files = sorted({m[1] for m in MUTATIONS})
report = {"ticket": "MSGR-33.7-IOS", "generatedBy": "scripts/screenshot-dot-red-proof.sh",
          "generator": {"sha256": sha(root / "scripts/screenshot-dot-red-proof.sh")},
          "sources": [{"file": f, "sha256": sha(root / f)} for f in files],
          "mutations": runs, "realTree": green, "allHold": ok}
out.write_text(json.dumps(report, indent=2) + "\n")
print("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
sys.exit(0 if ok else 1)
PY
