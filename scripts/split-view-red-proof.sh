#!/bin/bash
# MSGR-32.12-IOS: pre-fix red proof — each new test pins its behaviour, so reverting that behaviour turns it red.
#
#   bash scripts/split-view-red-proof.sh
#
# A copy of this checkout (tracked + untracked, not ignored) under .build/split-view-red-proof/ gets ONE named
# mutation at a time — never this checkout's sources — each reverting one guarantee of the ticket (every replacement
# must match exactly once, so a drifted source fails loudly instead of silently testing an unmutated tree). Under each
# mutation the named suite is built and run and must FAIL as tests (a build failure stops the proof). Then every named
# suite runs on this checkout and must PASS. Writes docs/evidence/msgr-32-12-ios/red-proof.json; swift test output
# stays under .build/. Exit 0 only when every expected outcome held. Run it through the lane's lifecycle wrapper.
#
# The device-level pre-fix red for AC4 (IPadChatSelectionUITests on a merge-base tree) is a separate producer: it
# needs a simulator build, which this SwiftPM-only proof never makes.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/split-view-red-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-32-12-ios"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"

python3 - "$ROOT" "$COPY" "$WORK" "$EVIDENCE/red-proof.json" <<'PY'
import hashlib, json, re, shutil, subprocess, sys
from pathlib import Path

root, copy, work, out = (Path(p) for p in sys.argv[1:5])
COLUMNS = "Sources/MsgrAppShell/SplitShellView+Chats.swift"
SIDEBAR = "Sources/MsgrChatsFeature/ChatListModel+Sidebar.swift"
COLUMN_VIEW = "Sources/MsgrChatsFeature/ChatListColumnView.swift"
CONVERSATION_STYLE = "Sources/MsgrConversationFeature/ConversationStyle+Column.swift"
COUNTS = "Sources/MsgrStorage/ConversationStore+Folders.swift"
MUTATIONS = [
    # AC2: without the id keying, choosing another chat keeps the old screen and its model, so it never stops.
    ("conversation column no longer keyed by its chat", COLUMNS, "                .id(conversationID)\n", "",
     "MsgrAppShellTests.SplitChatsHostTests"),
    # AC1: the title is the selected folder's name.
    ("title pinned to All chats", SIDEBAR,
     '        sidebarFolders.first { $0.filter == filter }?.title ?? "All chats"\n', '        "All chats"\n',
     "MsgrChatsFeatureTests.ChatListSidebarFoldersTests"),
    # AC1: every folder row shows its count.
    ("sidebar count dropped", SIDEBAR, "count: allChatsCount,", "count: 0,",
     "MsgrChatsFeatureTests.ChatListSidebarFoldersTests"),
    # AC1: a message request is never counted.
    ("requests counted in All chats", COUNTS, "            FROM conversations WHERE request_state = 'accepted'\n",
     "            FROM conversations\n", "MsgrStorageTests.ChatListCountsTests"),
    # AC3: the banner is drawn above the rows.
    ("request banner never drawn", COLUMN_VIEW,
     "                if let model, model.showsRequestRow {\n                    requestBanner(count: model.requestCount)\n                }\n",
     "", "MsgrAppShellTests.SplitChatsHostTests"),
    # Task 3: the conversation column's bubbles are capped at 460 pt, the compact screen's at 280 pt.
    ("column bubble cap 280", CONVERSATION_STYLE, "layout == .column ? MsgrMetric.splitBubbleMaxWidth : bubbleMaxWidth",
     "bubbleMaxWidth", "MsgrConversationFeatureTests.ConversationStyleColumnTests"),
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
report = {"ticket": "MSGR-32.12-IOS", "generatedBy": "scripts/split-view-red-proof.sh",
          "generator": {"sha256": sha(root / "scripts/split-view-red-proof.sh")},
          "sources": [{"file": f, "sha256": sha(root / f)} for f in files],
          "mutations": runs, "realTree": green, "allHold": ok}
out.write_text(json.dumps(report, indent=2) + "\n")
print("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
sys.exit(0 if ok else 1)
PY
