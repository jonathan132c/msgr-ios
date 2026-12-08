#!/usr/bin/env python3
"""No view chooses its layout from the device idiom (MSGR-32.1-IOS).

One rule for layout everywhere: regular vs compact is decided by `@Environment(\\.horizontalSizeClass)`, never by
`UIDevice.current.userInterfaceIdiom`, the model name or the screen size. An iPad in Split View or Slide Over can be
compact; an iPhone Duo is compact folded and regular unfolded — an idiom check gets both wrong. The device type is used
only for ACCOUNT behaviour (MSGR-32.2-IOS), in the one allow-listed account-mode file (which need not exist yet).

Outside that file, app code (Sources/, App/ and the extensions' shims) may not mention `userInterfaceIdiom` in code;
comments are ignored, so prose may name the forbidden call.

    python3 scripts/ci/layout_idiom.py [ROOT ...]   # default: the app code roots; exit 1 and file:line per finding
    python3 scripts/ci/layout_idiom.py --self-test  # the committed bad fixture is flagged, the good one is not
"""
import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_ROOTS = ('Sources', 'App', 'ShareExtension', 'NotificationServiceExtension')
# MSGR-32.2-IOS's account mode (a linked iPad never registers): the ONLY place device type may be read.
ALLOWED = ('Sources/MsgrAppShell/AccountMode.swift',)
FIXTURES = Path(__file__).resolve().with_name('fixtures') / 'layout-idiom'
IDIOM = re.compile(r'\buserInterfaceIdiom\b')


def code_lines(text):
    """The source with block and line comments blanked, line numbers kept."""
    text = re.sub(r'/\*.*?\*/', lambda match: '\n' * match.group(0).count('\n'), text, flags=re.S)
    return [re.sub(r'//.*$', '', line) for line in text.splitlines()]


def is_allowed(path):
    """True only for the allow-listed account-mode file, by its path from the repo root."""
    try:
        return Path(path).resolve().relative_to(ROOT).as_posix() in ALLOWED
    except ValueError:
        return False


def findings(path, text, allowed=None):
    if allowed is None:
        allowed = is_allowed(path)
    if allowed:
        return []
    return [(path, number, line.strip()) for number, line in enumerate(code_lines(text), start=1)
            if IDIOM.search(line)]


def scan(paths):
    found = []
    for base in paths:
        base = Path(base)
        files = [base] if base.is_file() else sorted(base.rglob('*.swift'))
        for path in files:
            found += findings(path, path.read_text(encoding='utf-8'))
    return found


def report(found):
    for path, line, text in found:
        print(f'{path}:{line}: chooses layout from the device idiom: {text}')
    if found:
        print('  Decide regular vs compact with @Environment(\\.horizontalSizeClass); device type is for account'
              f' behaviour only, in {", ".join(ALLOWED)}.')


def self_test():
    bad = FIXTURES / 'bad-idiom-layout.swift.fixture'
    good = FIXTURES / 'good-size-class-layout.swift.fixture'
    bad_found = findings(bad, bad.read_text(encoding='utf-8'), allowed=False)
    good_found = findings(good, good.read_text(encoding='utf-8'), allowed=False)
    # The exemption is the one allow-listed PATH: the same code anywhere else is flagged.
    exempt = findings(ROOT / ALLOWED[0], bad.read_text(encoding='utf-8'))
    namesake = findings(ROOT / 'Sources' / 'MsgrDesign' / 'AccountMode.swift', bad.read_text(encoding='utf-8'))
    expected = [8, 15]
    ok = ([line for _, line, _ in bad_found] == expected and not good_found and not exempt
          and [line for _, line, _ in namesake] == expected)
    if ok:
        print('ok: layout-idiom flags an idiom-based layout and accepts the size class and the account-mode file')
        return 0
    print('FAIL: layout-idiom self-test')
    report(bad_found + good_found + exempt)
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
        print(f'FAIL: {len(found)} layout decision(s) read the device idiom')
        return 1
    print('ok: no view chooses its layout from userInterfaceIdiom')
    return 0


if __name__ == '__main__':
    sys.exit(main())
