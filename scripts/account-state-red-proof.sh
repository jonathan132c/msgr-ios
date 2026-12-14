#!/bin/bash
# MSGR-32.4-IOS: pre-fix red proof — each new suite pins its behaviour, so reverting that behaviour turns it red.
#
#   bash scripts/account-state-red-proof.sh
#
# A copy of this checkout (tracked + untracked, not ignored) under .build/account-state-red-proof/ gets ONE named
# mutation at a time — never this checkout's sources — each reverting one guarantee of the ticket (every replacement
# must match exactly once, so a drifted source fails loudly instead of silently testing an unmutated tree). Under each
# mutation the named suites are built and run and must FAIL as tests (a build failure stops the proof). Then every named
# suite runs on this checkout and must PASS. M1 is the literal pre-fix code: a linked device had no other device to sync
# to, so the iPad sent nothing. Writes docs/evidence/msgr-32-4-ios/red-proof.json; swift test output stays under .build/.
# Exit 0 only when every expected outcome held. Run it through the lane's lifecycle wrapper.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/account-state-red-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-32-4-ios"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"

python3 - "$ROOT" "$COPY" "$WORK" "$EVIDENCE/red-proof.json" <<'PY'
import hashlib, json, re, shutil, subprocess, sys
from pathlib import Path

root, copy, work, out = (Path(p) for p in sys.argv[1:5])
SYNC = "Sources/MsgrProtocol/MessageSender+Sync.swift"
LINKED = "Sources/MsgrProtocol/MessageSender+LinkedSync.swift"
CHANNEL_SRC = "Sources/MsgrAppShell/AccountStateChannel.swift"
DELIVERY = "Sources/MsgrAppShell/AppEnvironment+Delivery.swift"
DOCUMENT = "Sources/MsgrProtocol/ContentDocument+AccountState.swift"
PUBLISHER = "Sources/MsgrProtocol/AccountStatePublisher.swift"
TARGETS = "MsgrProtocolTests.LinkedSyncTargetsTests"
PRODUCER = "MsgrProtocolTests.LinkedAccountStateProducerTests"
CONSUMER = "MsgrProtocolTests.LinkedAccountStateConsumerTests"
CHANNEL = "MsgrAppShellTests.AccountStateChannelTests"
WIRING = "MsgrAppShellTests.LinkedAccountStateWiringTests"
MUTATIONS = [
    ("M1 a linked device has no other device again (the literal pre-fix code)", SYNC,
     "guard credential.deviceId == EnvelopeProcessor.primaryDeviceId else { return linkedInitialTargets() }\n",
     "guard credential.deviceId == EnvelopeProcessor.primaryDeviceId else { return [] }\n", [TARGETS, PRODUCER]),
    ("M2 a linked device no longer learns the missing devices from the relay's 409", LINKED,
     "let learned = Set(current).subtracting(mismatch.extraDevices).union(mismatch.missingDevices)\n",
     "let learned = Set(current).subtracting(mismatch.extraDevices)\n", [TARGETS]),
    ("M3 the start gate is removed: a linked publisher starts at once", CHANNEL_SRC,
     "            guard linked else {\n", "            guard linked && false else {\n", [CHANNEL, WIRING]),
    ("M4 the process progress feed is not wired, so a linked device never starts", DELIVERY,
     "            completions: completions\n", "            completions: AsyncStream<InitialStateProgress> { $0.finish() }\n",
     [WIRING]),
    ("M5 privacySync is not read by the consumer", DOCUMENT,
     "            return privacySync(in: wire, at: timestamp)\n", "            return nil\n", [CONSUMER]),
    ("M6 a failed send drops the queued publication", PUBLISHER,
     "            case .failed:\n                return completed\n",
     "            case .failed:\n                guard (try? store.complete(outboxID: outboxID)) != nil else { return completed }\n"
     "                completed += 1\n", [PRODUCER]),
]
FILTERS = sorted({s for m in MUTATIONS for s in m[4]})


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
    status = sh(copy, ["swift", "test", "--skip-build", "--filter", "|".join(suites)], log)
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
report = {"ticket": "MSGR-32.4-IOS", "generatedBy": "scripts/account-state-red-proof.sh",
          "generator": {"sha256": sha(root / "scripts/account-state-red-proof.sh")},
          "sources": [{"file": f, "sha256": sha(root / f)} for f in files],
          "mutations": runs, "realTree": green, "allHold": ok}
out.write_text(json.dumps(report, indent=2) + "\n")
print("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
sys.exit(0 if ok else 1)
PY
