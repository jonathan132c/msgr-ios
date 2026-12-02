#!/usr/bin/env python3
"""MSGR-27.1-IOS: every SwiftUI `Button` under App/ and Sources/ draws the shared press style.

For each `Button(` / `Button {` the audit reads the button's own modifier chain and then the chain of
every enclosing block, innermost first. A button passes when the first `.buttonStyle(...)` it meets is
`MsgrPressStyle`, or when it is an action of a native menu, context menu, confirmation dialog or alert
(those are painted by MenuPressObserver / the window observer). A button with NO style at all, or with
any other style, fails. A raw `UIButton(` passes only in a file that attaches `MsgrNativePressPaint`.
No file is exempt, DEBUG UI-test probes included.

Usage: press_style_audit.py [ROOT]      exit 0 = every button styled, 1 = violations listed
       press_style_audit.py --self-test  proves the audit goes red on unstyled and plain buttons
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

BUTTON = re.compile(r"(?<![.\w])Button\s*[({]")
UIBUTTON = re.compile(r"(?<![.\w])UIButton\s*\(")
NATIVE_CONTAINERS = {
    "Menu", "MsgrPressMenu", "contextMenu", "msgrPressContextMenu",
    "confirmationDialog", "alert", "msgrPressDialog",
    # Not drawn at all: VoiceOver custom actions.
    "accessibilityActions",
}
DECLARATION = re.compile(r"\b(?:var|func|struct|class|enum)\s+(\w+)[^{};]*$")
SHARED = "buttonStyle(MsgrPressStyle"


def blank(source: str) -> str:
    """Comments and string literals replaced by spaces; offsets and newlines kept."""
    out = list(source)
    i, n = 0, len(source)

    def wipe(start: int, end: int) -> None:
        for k in range(start, end):
            if out[k] != "\n":
                out[k] = " "

    while i < n:
        if source.startswith("//", i):
            end = source.find("\n", i)
            end = n if end < 0 else end
            wipe(i, end)
            i = end
        elif source.startswith("/*", i):
            end = source.find("*/", i + 2)
            end = n if end < 0 else end + 2
            wipe(i, end)
            i = end
        elif source.startswith('"""', i):
            end = source.find('"""', i + 3)
            end = n if end < 0 else end + 3
            wipe(i, end)
            i = end
        elif source[i] == '"':
            j, depth = i + 1, 0
            while j < n:
                if source[j] == "\\" and j + 1 < n and source[j + 1] == "(":
                    depth += 1
                    j += 2
                    continue
                if source[j] == "\\":
                    j += 2
                    continue
                if depth and source[j] == ")":
                    depth -= 1
                elif not depth and source[j] in '"\n':
                    break
                j += 1
            wipe(i, min(j + 1, n))
            i = j + 1
        else:
            i += 1
    return "".join(out)


def match_close(text: str, start: int) -> int:
    """Index just past the bracket that closes text[start]."""
    pairs = {"(": ")", "{": "}", "[": "]"}
    stack = [pairs[text[start]]]
    i = start + 1
    while i < len(text) and stack:
        c = text[i]
        if c in pairs:
            stack.append(pairs[c])
        elif stack and c == stack[-1]:
            stack.pop()
        i += 1
    return i


def skip_ws(text: str, i: int) -> int:
    while i < len(text) and text[i].isspace():
        i += 1
    return i


def call_end(text: str, i: int) -> int:
    """Past a call's argument list and trailing closures (`label: { }` included)."""
    i = skip_ws(text, i)
    if i < len(text) and text[i] == "(":
        i = match_close(text, i)
    while True:
        j = skip_ws(text, i)
        if j < len(text) and text[j] == "{":
            i = match_close(text, j)
            continue
        label = re.match(r"\w+\s*:\s*\{", text[j:])
        if label:
            i = match_close(text, j + label.end() - 1)
            continue
        return i


def chain(text: str, i: int) -> list[str]:
    """The modifiers chained after position i, in order."""
    mods = []
    while True:
        j = skip_ws(text, i)
        m = re.match(r"\.(\w+)", text[j:])
        if not m:
            return mods
        end = call_end(text, j + m.end())
        mods.append(re.sub(r"\s+", "", text[j + 1:end]))
        i = end


def style_verdict(mods: list[str]) -> str | None:
    for mod in mods:
        if mod.startswith(SHARED):
            return "shared"
        if mod.startswith("buttonStyle("):
            return "other"
    return None


def opener_name(text: str, brace: int) -> str:
    """The identifier whose trailing closure starts at `brace` (skipping its argument list)."""
    i = brace - 1
    while i >= 0 and text[i].isspace():
        i -= 1
    if i >= 0 and text[i] == ")":
        depth = 0
        while i >= 0:
            if text[i] == ")":
                depth += 1
            elif text[i] == "(":
                depth -= 1
                if depth == 0:
                    break
            i -= 1
        i -= 1
        while i >= 0 and text[i].isspace():
            i -= 1
    if i >= 0 and text[i] == ":":
        i -= 1
        while i >= 0 and text[i].isspace():
            i -= 1
    end = i + 1
    while i >= 0 and (text[i].isalnum() or text[i] == "_"):
        i -= 1
    return text[i + 1:end]


def brace_pairs(text: str) -> dict[int, int]:
    """Each `{` offset mapped to the offset just past its `}`."""
    pairs: dict[int, int] = {}
    stack: list[int] = []
    for k, c in enumerate(text):
        if c == "{":
            stack.append(k)
        elif c == "}" and stack:
            pairs[stack.pop()] = k + 1
    return pairs


def enclosing_blocks(pairs: dict[int, int], pos: int) -> list[int]:
    """Opening-brace offsets enclosing pos, innermost first."""
    return sorted((o for o, c in pairs.items() if o < pos < c), reverse=True)


def declared_name(text: str, brace: int) -> str:
    """The var / func / type whose body starts at `brace`, if any."""
    head = text[max(0, brace - 400):brace]
    head = re.split(r"[{};]", head)[-1]
    m = DECLARATION.search(head)
    return m.group(1) if m else ""


def native_references(text: str) -> set[str]:
    """Views placed as a native menu / dialog / accessibility-action block's content: a type constructed
    there (`MessageContextMenu(…)`) or a property standing alone as one of its statements (`removePhoto`)."""
    names: set[str] = set()
    for start, end in brace_pairs(text).items():
        if opener_name(text, start) in NATIVE_CONTAINERS:
            block = text[start + 1:end - 1]
            names |= set(re.findall(r"\b([A-Z]\w*)\s*\(", block))
            names |= set(re.findall(r"(?m)^\s*([a-z_]\w*)\s*$", block))
    return names - {"body", "Button"}


def bound_verdict(text: str, start: int, end: int) -> str | None:
    """`let trigger = Button { … }` styled later as `trigger.buttonStyle(…)` in the same scope."""
    bind = re.search(r"\blet\s+(\w+)\s*=\s*$", text[max(0, start - 80):start])
    if not bind:
        return None
    for use in re.finditer(rf"\b{bind.group(1)}\b", text[end:]):
        verdict = style_verdict(chain(text, end + use.end()))
        if verdict:
            return verdict
    return None


def audit_text(path: str, source: str, native_names: set[str] | None = None) -> list[str]:
    text = blank(source)
    native_names = native_references(text) if native_names is None else native_names
    pairs = brace_pairs(text)
    problems = []
    for m in BUTTON.finditer(text):
        line = text.count("\n", 0, m.start()) + 1
        end = call_end(text, m.end() - 1)
        verdict = style_verdict(chain(text, end)) or bound_verdict(text, m.start(), end)
        native = False
        if verdict is None:
            for brace in enclosing_blocks(pairs, m.start()):
                if opener_name(text, brace) in NATIVE_CONTAINERS or declared_name(text, brace) in native_names:
                    native = True
                    break
                verdict = style_verdict(chain(text, pairs[brace]))
                if verdict:
                    break
        if native or verdict == "shared":
            continue
        reason = "uses another button style" if verdict == "other" else "has no button style"
        problems.append(f"{path}:{line}: Button {reason} (expected MsgrPressStyle)")
    if UIBUTTON.search(text) and "MsgrNativePressPaint" not in text:
        for m in UIBUTTON.finditer(text):
            line = text.count("\n", 0, m.start()) + 1
            problems.append(f"{path}:{line}: UIButton without MsgrNativePressPaint")
    return problems


def audit(root: Path) -> tuple[int, list[str]]:
    files = sorted(p for d in ("App", "Sources") for p in (root / d).rglob("*.swift"))
    sources = {path: path.read_text(encoding="utf-8") for path in files}
    # A menu's content can be a view or property declared in another file (e.g. MessageContextMenu).
    native_names: set[str] = set()
    for source in sources.values():
        native_names |= native_references(blank(source))
    problems: list[str] = []
    buttons = 0
    for path, source in sources.items():
        buttons += len(BUTTON.findall(blank(source)))
        problems += audit_text(str(path.relative_to(root)), source, native_names)
    return buttons, problems


SELF_TEST = {
    "unstyled": ("struct A: View { var body: some View { Button { go() } label: { Text(\"x\") } } }", 1),
    "plain": ("struct A: View { var body: some View { Button(\"x\") { go() }\n .buttonStyle(.plain) } }", 1),
    "own": ("struct A: View { var body: some View { Button(\"x\") { go() }\n .buttonStyle(MsgrPressStyle()) } }", 0),
    "container": (
        "struct A: View { var body: some View { HStack { Button(\"x\") { go() } }"
        "\n .buttonStyle(MsgrPressStyle(paintsLabel: false)) } }",
        0,
    ),
    "inner-plain-wins": (
        "struct A: View { var body: some View { HStack { Button(\"x\") { go() }.buttonStyle(.plain) }"
        "\n .buttonStyle(MsgrPressStyle()) } }",
        1,
    ),
    "menu-action": ("struct A: View { var body: some View { Menu { Button(\"x\") { go() } } label: { L() }"
                    "\n .buttonStyle(MsgrPressStyle()) } }", 0),
    "uibutton": ("let b = UIButton(type: .custom)", 1),
    "uibutton-painted": ("let b = UIButton(type: .custom); MsgrNativePressPaint.attached(to: b, identifier: nil)", 0),
    "comment": ("// Button { } in a comment\nlet s = \"Button(\"", 0),
    "menu-content-elsewhere": (
        "struct Items: View { var body: some View { Button(\"x\") { go() } } }\n"
        "struct A: View { var body: some View { Text(\"t\").msgrPressContextMenu {\n Items()\n } } }",
        0,
    ),
    "dialog-property": (
        "struct A: View { var body: some View { T().confirmationDialog(\"t\", isPresented: $p) {\n remove\n }"
        " }\n var remove: some View { Button(\"r\") { go() } } }",
        0,
    ),
    "unrelated-property-not-exempt": (
        "struct A: View { var body: some View { T().confirmationDialog(\"t\", isPresented: $p) {\n remove\n }"
        " }\n var other: some View { Button(\"r\") { go() } } }",
        1,
    ),
    "bound-then-styled": (
        "func b() -> some View { let trigger = Button { go() } label: { L() }\n"
        " return trigger\n .buttonStyle(MsgrPressStyle()) }",
        0,
    ),
    "bound-unstyled": ("func b() -> some View { let trigger = Button { go() } label: { L() }\n return trigger }", 1),
}


def self_test() -> int:
    failed = 0
    for name, (source, expected) in SELF_TEST.items():
        got = len(audit_text(name, source))
        if got != expected:
            print(f"self-test FAIL {name}: expected {expected} finding(s), got {got}")
            failed += 1
    print("self-test " + ("FAILED" if failed else f"passed ({len(SELF_TEST)} cases)"))
    return 1 if failed else 0


def main(argv: list[str]) -> int:
    if argv[1:2] == ["--self-test"]:
        return self_test()
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parent.parent
    buttons, problems = audit(root)
    for problem in problems:
        print(problem)
    print(f"press-style audit: {buttons} Button(s) in App + Sources, {len(problems)} violation(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
