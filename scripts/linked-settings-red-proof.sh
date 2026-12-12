#!/bin/bash
# MSGR-32.15-IOS: pre-fix red proof — each new test pins its behaviour, so reverting that behaviour turns it red.
#
#   bash scripts/linked-settings-red-proof.sh
#
# A copy of this checkout (tracked + untracked, not ignored) under .build/linked-settings-red-proof/ gets ONE named
# mutation at a time — never this checkout's sources — each reverting one guarantee of the ticket (every replacement
# must match exactly once, so a drifted source fails loudly instead of silently testing an unmutated tree). Under each
# mutation the named suite is built and run and must FAIL as tests (a build failure stops the proof). Then every named
# suite runs on this checkout and must PASS. Writes docs/evidence/msgr-32-15-ios/red-proof.json; swift test output
# stays under .build/. Exit 0 only when every expected outcome held. Run it through the lane's lifecycle wrapper.
# The new suites do not compile against the pre-fix tree, so a compile failure there would prove nothing: the proof is
# mutation-based instead.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/linked-settings-red-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-32-15-ios"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"

python3 - "$ROOT" "$COPY" "$WORK" "$EVIDENCE/red-proof.json" <<'PY'
import hashlib, json, re, shutil, subprocess, sys
from pathlib import Path

root, copy, work, out = (Path(p) for p in sys.argv[1:5])
BUILDER = "Sources/MsgrSettingsFeature/SettingsRowBuilder.swift"
DEVICES = "Sources/MsgrSettingsFeature/LinkedDevicesModel.swift"
ENVIRONMENT = "Sources/MsgrAppShell/AppEnvironment.swift"
BUILDER_SUITE = "MsgrSettingsFeatureTests.SettingsRowBuilderTests"
DEVICES_SUITE = "MsgrSettingsFeatureTests.LinkedDevicesThisDeviceTests"
WIRING_SUITE = "MsgrAppShellTests.LinkedSettingsWiringTests"
MUTATIONS = [
    ("the gate allows every control in every mode", BUILDER,
     "        case .linkedDevice: false\n", "        case .linkedDevice: true\n", BUILDER_SUITE),
    ("the Privacy list ignores the gate", BUILDER,
     "            return allows(.registrationLock, in: mode) ? row : nil\n", "            return row\n", BUILDER_SUITE),
    ("Secure backups always opens recovery-key setup", BUILDER,
     "allows(.recoveryKeySetup, in: mode) ? .recoveryKeySetup : .phoneStatusReadOnly", ".recoveryKeySetup",
     BUILDER_SUITE),
    ("a linked device lists the phone's devices", DEVICES,
     "        guard !isThisDeviceScope else { return [] }\n", "", DEVICES_SUITE),
    ("the shell ignores the mode it was given", ENVIRONMENT,
     "            accountMode: mode,\n            store: preferences,\n            registrationLock: ClientRegistrationLock",
     "            accountMode: .phone,\n            store: preferences,\n            registrationLock: ClientRegistrationLock",
     WIRING_SUITE),
    ("linking ignores the scope", DEVICES,
     "        guard !isThisDeviceScope, !isLinking, !isTransferringHistory else { return }\n",
     "        guard !isLinking, !isTransferringHistory else { return }\n", DEVICES_SUITE),
]
FILTERS = sorted({m[4] for m in MUTATIONS})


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
for index, (title, rel, old, new, suite) in enumerate(MUTATIONS):
    target = copy / rel
    original = (root / rel).read_text()
    if original.count(old) != 1:
        sys.exit(f"mutation '{title}': expected exactly one match in {rel}")
    target.write_text(original.replace(old, new))
    build = work / f"mutation-{index}-build.log"
    if sh(copy, ["swift", "build", "--build-tests"], build) != 0:
        sys.exit(f"mutation '{title}': the tests did not build (see {build})")
    log = work / f"mutation-{index}.log"
    status = sh(copy, ["swift", "test", "--skip-build", "--filter", suite], log)
    result = cases(log)
    red = status != 0 and bool(result["failed"])
    ok &= red
    runs.append({"mutation": title, "file": rel, "suite": suite, "exit": status, "failedTests": result["failed"],
                 "expected": "red", "holds": red})
    shutil.copyfile(root / rel, target)
    print(f"{'ok  ' if red else 'FAIL'} red under '{title}': {suite} exit {status} {result['failed']}")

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
report = {"ticket": "MSGR-32.15-IOS", "generatedBy": "scripts/linked-settings-red-proof.sh",
          "generator": {"sha256": sha(root / "scripts/linked-settings-red-proof.sh")},
          "sources": [{"file": f, "sha256": sha(root / f)} for f in files],
          "mutations": runs, "realTree": green, "allHold": ok}
out.write_text(json.dumps(report, indent=2) + "\n")
print("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
sys.exit(0 if ok else 1)
PY
