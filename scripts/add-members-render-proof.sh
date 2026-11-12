#!/bin/bash
# MSGR-6.8-IOS: proves AddMembersRenderTests now assert the element each case is meant to draw, not byte inequality
# (docs/msgr-6-8-ios-render-proof.md).
#
#   bash scripts/add-members-render-proof.sh [BASE]
#
# BASE (default: origin/main) supplies the PRE-FIX AddMembersRenderTests.swift (the XCTAssertNotEqual(TIFF, TIFF)
# form). A copy of this checkout (tracked + untracked, not ignored) under .build/add-members-render-proof/ gets two
# mutations of AddMembersView.swift, one at a time — never this checkout's sources:
#
#   A  the intended screen change of picking reverted to a no-op: the chip row is never drawn and the Add button keeps
#      "Select people to add", while an UNRELATED styling change (the footer divider's fill follows the selection)
#      keeps the picked render's bytes different from the idle one.
#   B  the 403 line never drawn, while the footer divider's fill follows the failure (unrelated styling again).
#
# Under each mutation it runs the PRE-FIX test file (must PASS: byte inequality conceals the regression) and the NEW
# test file (must FAIL as tests, not as a build: A on the chip and button-label assertions, B on the error copy). Then
# it runs the new tests on this checkout (must PASS). Each run's <run>.exit, the applied mutation diffs and summary.txt
# go to docs/evidence/msgr-6-8-ios/ (committed: the retained pre-fix red runs). Each run's swift test output goes there
# too as <run>.log, which .gitignore's *.log keeps local only. Build logs stay under .build/. Exit 0 only when every
# expected outcome held.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${1:-origin/main}"
WORK="$ROOT/.build/add-members-render-proof"
COPY="$WORK/tree"
EVIDENCE="$ROOT/docs/evidence/msgr-6-8-ios"
VIEW="Sources/MsgrConversationFeature/AddMembersView.swift"
TESTS="Tests/MsgrConversationFeatureTests/AddMembersRenderTests.swift"
FILTER="MsgrConversationFeatureTests.AddMembersRenderTests"

rm -rf "$WORK"
mkdir -p "$COPY" "$EVIDENCE"
rm -f "$EVIDENCE"/*.log "$EVIDENCE"/*.exit "$EVIDENCE/mutations.diff" "$EVIDENCE/summary.txt"

(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf -) | tar -xf - -C "$COPY"
git -C "$ROOT" show "$BASE:$TESTS" >"$WORK/prefix-tests.swift"
cp "$COPY/$TESTS" "$WORK/new-tests.swift"
cp "$COPY/$VIEW" "$WORK/view.swift"
if cmp -s "$WORK/prefix-tests.swift" "$WORK/new-tests.swift"; then
    echo "BASE ($BASE) already carries the new test file: no pre-fix assertions to compare" >&2
    exit 1
fi

# mutate <A|B>: AddMembersView.swift as checked out, with mutation <A|B> applied (each replacement must match once,
# so a drifted view fails loudly instead of silently testing an unmutated screen).
mutate() {
    python3 - "$WORK/view.swift" "$COPY/$VIEW" "$1" <<'PY'
import sys
source, target, which = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(source).read()
divider = "                .fill(AddMembersStyle.footerDivider)\n"
mutations = {
    "A": [
        ("            if !model.selection.isEmpty {\n                AddMembersChips(model: model)\n            }\n", ""),
        ("                title: model.addLabel,\n", "                title: AddMembersPresenter.selectPeople,\n"),
        (divider, "                .fill(model.selection.isEmpty ? AddMembersStyle.footerDivider : AddMembersStyle.muted)\n"),
    ],
    "B": [
        (
            "            if let failure = model.failureText {\n"
            "                Text(failure)\n"
            "                    .font(AddMembersStyle.captionFont)\n"
            "                    .foregroundStyle(AddMembersStyle.failure)\n"
            "                    .multilineTextAlignment(.center)\n"
            "                    .accessibilityIdentifier(\"add-members-failure\")\n",
            "            if model.failureText != nil {\n",
        ),
        (divider, "                .fill(model.failure == nil ? AddMembersStyle.footerDivider : AddMembersStyle.failure)\n"),
    ],
}
for old, new in mutations[which]:
    if text.count(old) != 1:
        sys.exit(f"mutation {which}: expected exactly one match of {old!r}")
    text = text.replace(old, new)
open(target, "w").write(text)
PY
    (cd "$WORK" && diff -u "view.swift" "tree/$VIEW" || true) | sed "s|^+++ tree/|+++ mutation-$1/|" \
        >>"$EVIDENCE/mutations.diff"
}

# run <tree> <name>: builds the tests (log under .build/, a build failure stops the proof), then runs the render
# tests, keeping their output and exit status as evidence.
run() {
    local tree=$1 name=$2
    if ! (cd "$tree" && swift build --build-tests >"$WORK/$name-build.log" 2>&1); then
        echo "$name: the tests did not build (see $WORK/$name-build.log)" >&2
        exit 1
    fi
    set +e
    (cd "$tree" && swift test --skip-build --filter "$FILTER") >"$EVIDENCE/$name.log" 2>&1
    echo $? >"$EVIDENCE/$name.exit"
    set -e
}

mutate A
cp "$WORK/prefix-tests.swift" "$COPY/$TESTS"
run "$COPY" mutation-a-prefix-assertions
cp "$WORK/new-tests.swift" "$COPY/$TESTS"
run "$COPY" mutation-a-new-assertions

mutate B
run "$COPY" mutation-b-new-assertions
cp "$WORK/prefix-tests.swift" "$COPY/$TESTS"
run "$COPY" mutation-b-prefix-assertions

run "$ROOT" fixed

python3 - "$EVIDENCE" "$BASE" <<'PY'
import re, sys
evidence, base = sys.argv[1], sys.argv[2]

def results(name):
    log = open(f"{evidence}/{name}.log").read()
    cases = dict(re.findall(r"Test Case '-\[\S+ (test\w+)\]' (passed|failed)", log))
    failures = re.findall(r"error: -\[\S+ (test\w+)\] : (.*)", log)
    status = int(open(f"{evidence}/{name}.exit").read())
    return status, cases, failures

checks = []
def expect(label, holds):
    checks.append((label, holds))

lines = [f"pre-fix assertions: {base}:Tests/MsgrConversationFeatureTests/AddMembersRenderTests.swift"]
runs = {}
for name in ("mutation-a-prefix-assertions", "mutation-a-new-assertions", "mutation-b-new-assertions",
             "mutation-b-prefix-assertions", "fixed"):
    status, cases, failures = runs[name] = results(name)
    lines.append(f"{name}: exit {status}")
    lines += [f"  {case}: {result}" for case, result in sorted(cases.items())]
    lines += [f"  failure {case}: {message}" for case, message in failures]

def failed_with(name, case, needle):
    _, cases, failures = runs[name]
    return cases.get(case) == "failed" and any(c == case and needle in m for c, m in failures)

for name in ("mutation-a-prefix-assertions", "mutation-b-prefix-assertions"):
    status, cases, _ = runs[name]
    expect(f"{name}: the pre-fix byte-inequality tests PASS under the mutation (concealment)",
           status == 0 and len(cases) == 2 and set(cases.values()) == {"passed"})
picking = "testPickingDrawsEachChipAndRelabelsTheButton"
forbidden = "testAForbiddenAddDrawsItsLineAndKeepsTheSelection"
expect("R1 missing chip row: the new chip assertion is RED under mutation A",
       failed_with("mutation-a-new-assertions", picking, "picking Mara drew no Mara chip"))
expect("R2 unchanged Add button label: the new label assertion is RED under mutation A",
       failed_with("mutation-a-new-assertions", picking, "picking two people did not relabel the Add button"))
expect("R3 missing 403 line: the new error-copy assertion is RED under mutation B",
       failed_with("mutation-b-new-assertions", forbidden, "the 403 line did not draw"))
status, cases, _ = runs["fixed"]
expect("fixed: every new render test PASSES on this checkout",
       status == 0 and len(cases) == 7 and set(cases.values()) == {"passed"})

lines += [f"{'OK  ' if holds else 'FAIL'} {label}" for label, holds in checks]
ok = all(holds for _, holds in checks)
lines.append("PROOF " + ("HOLDS" if ok else "DOES NOT HOLD"))
open(f"{evidence}/summary.txt", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if ok else 1)
PY
