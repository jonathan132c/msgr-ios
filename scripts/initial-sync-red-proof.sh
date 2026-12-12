#!/bin/bash
# MSGR-32.13-IOS: pre-fix red proof — each new test pins its behaviour, so reverting that behaviour turns it red.
#
#   bash scripts/initial-sync-red-proof.sh
#
# A copy of this checkout (tracked + untracked, not ignored) under .build/initial-sync-red-proof/ gets ONE named
# mutation at a time — never this checkout's sources — each reverting one guarantee of the ticket (every replacement
# must match exactly once, so a drifted source fails loudly instead of silently testing an unmutated tree). Under each
# mutation the named suite is built and run and must FAIL as tests (a build failure stops the proof). Then every named
# suite runs on this checkout and must PASS. Writes docs/evidence/msgr-32-13-ios/red-proof.json; swift test output stays
# under .build/. Exit 0 only when every expected outcome held. Run it through the lane's lifecycle wrapper.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/initial-sync-red-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-32-13-ios"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"

python3 - "$ROOT" "$COPY" "$WORK" "$EVIDENCE/red-proof.json" <<'PY'
import hashlib, json, re, shutil, subprocess, sys
from pathlib import Path

root, copy, work, out = (Path(p) for p in sys.argv[1:5])
REASSEMBLY = "Sources/MsgrProtocol/LinkedStateReassembly.swift"
IMPORT_STORE = "Sources/MsgrStorage/LinkedStateImportStore.swift"
DELIVERY = "Sources/MsgrAppShell/AppEnvironment+Delivery.swift"
MODEL = "Sources/MsgrAppShell/InitialSyncModel.swift"
SNAPSHOT = "Sources/MsgrProtocol/EnvelopeProcessor+Snapshot.swift"
DECODER = "Sources/MsgrProtocol/LinkedInitialStateDecoder.swift"
IMPORTER = "Sources/MsgrProtocol/LinkedStateImporter.swift"
ORDER = "MsgrProtocolTests.LinkedStateImporterOrderTests"
STORE = "MsgrStorageTests.LinkedStateImportStoreTests"
WIRING = "MsgrAppShellTests.InitialSyncWiringTests"
MODELS = "MsgrAppShellTests.InitialSyncModelTests"
FLOW = "MsgrProtocolTests.LinkedStateImportFlowTests"
DECODING = "MsgrProtocolTests.LinkedInitialStateDecoderTests"
PRIVACY = "MsgrProtocolTests.LinkedStateImportPrivacyTests"
STAMPED = """        _ = try MessageStore.applyPrivacy(
            SyncedPrivacy(
                readReceipts: settings.readReceipts,
                typingIndicators: settings.typingIndicators,
                linkPreviews: settings.linkPreviews,
                defaultTimerSeconds: settings.defaultTimerSeconds
            ),
            timestamp: timestamp,
            db: db
        )
"""
UNSTAMPED = """        try db.execute(
            sql: "UPDATE preferences SET read_receipts = ?, typing_indicators = ?, link_previews = ?, "
                + "default_timer_seconds = ? WHERE id = 1",
            arguments: [settings.readReceipts, settings.typingIndicators, settings.linkPreviews,
                        settings.defaultTimerSeconds]
        )
"""
SEND_ARM = "            sendNow()\n            armTimer()\n        }\n    }\n"
MUTATIONS = [
    ("M1 reassembly accepts a superseded or older response", REASSEMBLY,
     "            guard (chunk.timestamp, chunk.snapshotId) > (current.timestamp, current.snapshotId) else { return nil }\n",
     "", ORDER),
    ("M2 a direct conversation is inserted instead of merged by recipient", IMPORT_STORE,
     "            if let existing = try MessageStore.directConversation(db, of: aci) {\n"
     "                return existing\n            }\n", "", STORE),
    ("M3 makeProcessor installs no chunk handler", DELIVERY,
     "            snapshotChunkHandler: handlers.importer,\n", "            snapshotChunkHandler: nil,\n", WIRING),
    ("M4 resume() sends no request", MODEL, SEND_ARM, "            armTimer()\n        }\n    }\n", MODELS),
    ("M5 the overlay is dismissed on request instead of on completion", MODEL, SEND_ARM,
     "            sendNow()\n            state = .complete\n            armTimer()\n        }\n    }\n", MODELS),
    ("M6 the privacy version is not stamped, so the iPad echoes", IMPORT_STORE, STAMPED, UNSTAMPED, STORE),
    ("M7 the sourceDeviceId == 1 check is dropped", SNAPSHOT,
     "envelope.sourceDeviceId == Self.primaryDeviceId && localDeviceId != Self.primaryDeviceId\n",
     "localDeviceId != Self.primaryDeviceId\n", FLOW),
    ("M8 the decoder accepts unknown keys", DECODER,
     "keys.isSubset(of: shape.required.union(shape.optional))\n            && ", "", DECODING),
    ("M9 stop() does not cancel the stall timer", MODEL,
     "        pending = nil\n        timer?.cancel()\n        timer = nil\n        listener?.cancel()\n",
     "        pending = nil\n        listener?.cancel()\n", MODELS),
    ("M10 the importer stages the bytes in NSTemporaryDirectory", IMPORTER,
     "            let data = try LinkedInitialStateDecoder.decode(response.bytes)\n",
     "            let staged = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(\"initial-state-staged\")\n"
     "            try? response.bytes.write(to: staged)\n"
     "            let data = try LinkedInitialStateDecoder.decode(response.bytes)\n", PRIVACY),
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
report = {"ticket": "MSGR-32.13-IOS", "generatedBy": "scripts/initial-sync-red-proof.sh",
          "generator": {"sha256": sha(root / "scripts/initial-sync-red-proof.sh")},
          "sources": [{"file": f, "sha256": sha(root / f)} for f in files],
          "mutations": runs, "realTree": green, "allHold": ok}
out.write_text(json.dumps(report, indent=2) + "\n")
print("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
sys.exit(0 if ok else 1)
PY
