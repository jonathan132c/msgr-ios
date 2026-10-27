#!/usr/bin/env python3
"""Refuse the one formatting shape SwiftFormat versions disagree on (MSGR-17.1-IOS).

The nightly's format leg (`swiftformat --lint .` under the CI image's SwiftFormat, 0.63.1 at the time) went red on
a member chain wrapped inside a `guard` condition that the locally installed 0.64 accepted:

    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          let messageID = response.notification.request.content
              .userInfo[NotificationRoute.messageKey] as? String
    else { return }

The two versions indent that continuation line differently, so no single spelling passes both. This check does not
depend on which SwiftFormat is installed: it flags a continuation line that starts a member access (`.name`) and
continues the previous line's expression, inside a `guard` / `if` / `while` condition. Bind the value first instead.

    python3 scripts/ci/format-portability.py [PATH ...]   # default: the Swift roots; exit 1 on a finding
    python3 scripts/ci/format-portability.py --self-test  # the committed bad fixture is flagged, the good one is not
"""
import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_ROOTS = ('App', 'AppTests', 'Sources', 'Tests', 'UITests')
FIXTURES = Path(__file__).resolve().with_name('fixtures') / 'format-portability'
CONDITION = re.compile(r'^(?:\}?\s*else\s+if|guard|if|while)\b')
MEMBER = re.compile(r'^\.[A-Za-z_]')
# A previous line ending like this is an operand the `.name` line continues (a chain), not an operator, comma or
# opening bracket before an implicit member expression such as `.some` or `.init(...)`.
CONTINUES = re.compile(r'[A-Za-z0-9_)\]?!>]$')
MAX_CONDITION_LINES = 16


def code(line):
    """The line without a trailing `//` comment (good enough for condition lines, which carry no URLs)."""
    stripped = line.strip()
    if stripped.startswith('//'):
        return ''
    return re.sub(r'\s+//.*$', '', stripped)


def closes(keyword, text):
    if '{' in text:
        return True
    return keyword == 'guard' and re.search(r'(^|\s)else\b', text) is not None


def findings(path, text):
    lines = text.splitlines()
    found = []
    index = 0
    while index < len(lines):
        head = code(lines[index])
        match = CONDITION.match(head)
        if not match or closes(match.group(0), head):
            index += 1
            continue
        keyword = 'guard' if match.group(0) == 'guard' else 'if'
        previous = head
        end = min(len(lines), index + 1 + MAX_CONDITION_LINES)
        cursor = index + 1
        while cursor < end:
            current = code(lines[cursor])
            if current:
                if MEMBER.match(current) and CONTINUES.search(previous):
                    found.append((path, cursor + 1, lines[cursor].strip()))
                if closes(keyword, current):
                    break
                previous = current
            cursor += 1
        index = cursor + 1
    return found


def scan(paths):
    found = []
    for base in paths:
        base = Path(base)
        files = [base] if base.is_file() else sorted(
            p for p in base.rglob('*.swift') if '.build' not in p.relative_to(base).parts)
        for path in files:
            found += findings(path, path.read_text(encoding='utf-8'))
    return found


def report(found):
    for path, line, text in found:
        print(f'{path}:{line}: wrapped member chain inside a guard/if/while condition: {text}')
        print('  SwiftFormat versions indent this line differently; bind the value before the condition instead.')


def self_test():
    bad = FIXTURES / 'bad-guard-member-chain.swift.fixture'
    good = FIXTURES / 'good-bound-value.swift.fixture'
    bad_found = findings(bad, bad.read_text(encoding='utf-8'))
    good_found = findings(good, good.read_text(encoding='utf-8'))
    ok = [line for _, line, _ in bad_found] == [7] and not good_found
    if ok:
        print('ok: format-portability flags the pre-fix guard member chain and accepts the bound value')
        return 0
    print('FAIL: format-portability self-test')
    report(bad_found + good_found)
    return 1


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--self-test', action='store_true')
    parser.add_argument('paths', nargs='*')
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    paths = args.paths or [ROOT / root for root in DEFAULT_ROOTS if (ROOT / root).is_dir()]
    found = scan(paths)
    report(found)
    if found:
        return 1
    print('ok: no wrapped member chain inside a guard/if/while condition')
    return 0


if __name__ == '__main__':
    sys.exit(main())
