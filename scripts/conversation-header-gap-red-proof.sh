#!/bin/bash
# MSGR-27.21-IOS: pre-fix red proof — the header's action-button gap is pinned by a MEASURED test and a token test, so
# reverting either guarantee turns them red.
#
#   bash scripts/conversation-header-gap-red-proof.sh
#
# A copy of this checkout (tracked + untracked, not ignored) under .build/conversation-header-gap-red-proof/ gets ONE
# named mutation at a time — never this checkout's sources — each reverting one guarantee of the ticket (every
# replacement must match exactly once, so a drifted source fails loudly instead of silently testing an unmutated
# tree). Under each mutation the named suites are built and run and must FAIL as tests (a build failure stops the
# proof). Then every named suite runs on this checkout and must PASS. Writes
# docs/evidence/msgr-27-21-ios/red-proof.json; swift test output stays under .build/. Exit 0 only when every expected
# outcome held. Run it through the lane's lifecycle wrapper.
#
# The iPhone simulator passes (PressFeedbackUITests, ConversationUITests, the call UI tests) are separate producers: they
# need a simulator build, which this SwiftPM-only proof never makes.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/conversation-header-gap-red-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-27-21-ios"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"

python3 - "$ROOT" "$COPY" "$WORK" "$EVIDENCE/red-proof.json" <<'PY'
import hashlib, json, re, shutil, subprocess, sys
from pathlib import Path

root, copy, work, out = (Path(p) for p in sys.argv[1:5])
TOKENS = "Sources/MsgrDesign/Tokens+ConversationHeader.swift"
HEADER = "Sources/MsgrConversationFeature/ConversationHeader.swift"
GAP_SUITE = "MsgrConversationFeatureTests.ConversationHeaderActionGapTests"
STYLE_SUITE = "MsgrConversationFeatureTests.ConversationHeaderActionGapTokenTests"
MUTATIONS = [
    # AC1: the token goes back to the pre-change 8 pt, so the gap is not a third of the base value.
    ("action gap token back to 8 pt", TOKENS, "static let conversationHeaderActionGap: CGFloat = 3",
     "static let conversationHeaderActionGap: CGFloat = 8", [STYLE_SUITE, GAP_SUITE]),
    # AC1/AC2: the layout goes back to the base gap while the token still reads 3, so only the MEASURED test can tell.
    ("action group spaced by the base gap", HEADER, "HStack(spacing: ConversationStyle.headerActionGap)",
     "HStack(spacing: ConversationStyle.headerGap)", [GAP_SUITE]),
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
report = {"ticket": "MSGR-27.21-IOS", "generatedBy": "scripts/conversation-header-gap-red-proof.sh",
          "generator": {"sha256": sha(root / "scripts/conversation-header-gap-red-proof.sh")},
          "sources": [{"file": f, "sha256": sha(root / f)} for f in files],
          "mutations": runs, "realTree": green, "allHold": ok}
out.write_text(json.dumps(report, indent=2) + "\n")
print("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
sys.exit(0 if ok else 1)
PY
