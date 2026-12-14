#!/bin/bash
# MSGR-32.14-IOS: pre-fix red proof — each new suite pins its behaviour, so reverting that behaviour turns it red.
#
#   bash scripts/history-import-red-proof.sh
#
# A copy of this checkout (tracked + untracked, not ignored) under .build/history-import-red-proof/ gets ONE named
# mutation at a time — never this checkout's sources — each reverting one guarantee of the ticket (every replacement
# must match exactly once, so a drifted source fails loudly instead of silently testing an unmutated tree). Under each
# mutation the named suite is built and run and must FAIL as tests (a build failure stops the proof). Then every named
# suite runs on this checkout and must PASS. Writes docs/evidence/msgr-32-14-ios/red-proof.json; swift test output stays
# under .build/. Exit 0 only when every expected outcome held. Run it through the lane's lifecycle wrapper.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/history-import-red-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-32-14-ios"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"

python3 - "$ROOT" "$COPY" "$WORK" "$EVIDENCE/red-proof.json" <<'PY'
import hashlib, json, re, shutil, subprocess, sys
from pathlib import Path

root, copy, work, out = (Path(p) for p in sys.argv[1:5])
IMPORTER = "Sources/MsgrProtocol/HistoryImporter.swift"
STORE = "Sources/MsgrStorage/MessageStore+HistoryImport.swift"
COORDINATOR = "Sources/MsgrAppShell/HistoryImportCoordinator.swift"
LINK_MODEL = "Sources/MsgrAppShell/Registration/DeviceLinkModel.swift"
ENVELOPE = "Sources/MsgrProtocol/HistoryTransferEnvelope.swift"
CORRUPTION = "MsgrProtocolTests.HistoryImporterCorruptionTests"
WINDOW = "MsgrProtocolTests.HistoryImporterMediaWindowTests"
WIPE = "MsgrProtocolTests.HistoryImporterKeyWipeTests"
PRIVACY = "MsgrProtocolTests.HistoryImportPrivacyTests"
VECTOR = "MsgrProtocolTests.HistoryImporterVectorTests"
STORE_TESTS = "MsgrStorageTests.HistoryImportStoreTests"
COORDINATION = "MsgrAppShellTests.HistoryImportCoordinatorTests"
LINKING = "MsgrAppShellTests.DeviceLinkModelHistoryTests"
EARLY_MARKER = """                try db.execute(
                    sql: "INSERT INTO account_state_versions (key, timestamp, value) VALUES ('history-import', 0, ?)",
                    arguments: [archiveId]
                )
                let targets = try Self.targets(for: batch.conversations, db: db)
"""
MUTATIONS = [
    ("M1 the expiry check is removed, so an expired decision downloads", IMPORTER,
     "        guard now() < decision.expiresAt else { return .expired }\n", "", CORRUPTION),
    ("M2 the media-window filter is removed", IMPORTER,
     "                  HistoryTransferRules.includesMedia(messageTimestamp: timestamp, cutoff: cutoff),\n", "", WINDOW),
    ("M3 the archive key is never wiped", IMPORTER,
     "        key.wipe()\n        for url in work.downloaded {\n", "        for url in work.downloaded {\n", WIPE),
    ("M4 Start fresh is not its own outcome", COORDINATOR, "            end(.startFresh)\n", "            end(.refused)\n",
     COORDINATION),
    ("M5 the initial-state gate is removed from the coordinator", COORDINATOR,
     "        guard initialStateDone, state == .holding, let held, importing == nil else { return }\n",
     "        guard state == .holding, let held, importing == nil else { return }\n", COORDINATION),
    ("M6 the storage layer no longer re-checks the initial-state marker", STORE,
     "                guard try AccountStateVersions.value(db, key: LinkedStateImportStore.completionKey) != nil else {\n"
     "                    return .initialStateMissing\n                }\n", "", STORE_TESTS),
    ("M7 a failed import keeps the files it ingested", IMPORTER,
     "        for file in work.ingested {\n            try? attachments.delete(fileID: file.fileID)\n        }\n", "",
     PRIVACY),
    ("M8 the downloaded ciphertext is not deleted", IMPORTER,
     "        for url in work.downloaded {\n            try? FileManager.default.removeItem(at: url)\n        }\n", "",
     PRIVACY),
    ("M9 the marker is written before the messages", STORE,
     "                let targets = try Self.targets(for: batch.conversations, db: db)\n", EARLY_MARKER, STORE_TESTS),
    ("M10 the hand-off keeps the socket when the exchange fails", LINK_MODEL,
     "        channel?.cancel()\n        channel = nil\n        historyKey?.discard()\n", "        historyKey?.discard()\n",
     LINKING),
    ("M11 the binding check is bypassed when the decision is opened", ENVELOPE,
     "              plaintext.binding == expected\n", "              plaintext.binding == plaintext.binding\n", VECTOR),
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
report = {"ticket": "MSGR-32.14-IOS", "generatedBy": "scripts/history-import-red-proof.sh",
          "generator": {"sha256": sha(root / "scripts/history-import-red-proof.sh")},
          "sources": [{"file": f, "sha256": sha(root / f)} for f in files],
          "mutations": runs, "realTree": green, "allHold": ok}
out.write_text(json.dumps(report, indent=2) + "\n")
print("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
sys.exit(0 if ok else 1)
PY
