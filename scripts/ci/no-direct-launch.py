#!/usr/bin/env python3
"""Every UI-test launch goes through the ONE shared launch helper (MSGR-24.2-IOS).

The app under test crashed under XCUITest when its log volume tripped the unified-logging quarantine
(__LIBTRACE_CLIENT_QUARANTINED_DUE_TO_HIGH_LOGGING_VOLUME__). The mitigation is a launch configuration, so it only
holds if no test can launch the app any other way. Outside the helper file, UITests/ may not:

  - build an application: `XCUIApplication(` — except a system app by bundle identifier
    (`XCUIApplication(bundleIdentifier: "com.apple.springboard")`), which is never launched;
  - launch one: `.launch()` — except a suite's own `Self.launch(...)` wrapper, which calls the helper.

    python3 scripts/ci/no-direct-launch.py [ROOT ...]   # default: UITests; exit 1 and file:line on a finding
    python3 scripts/ci/no-direct-launch.py --self-test  # the committed bad fixture is flagged, the good one is not
"""
import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_ROOTS = ('UITests',)
HELPER = 'UITests/MsgrUITests/MsgrLaunch.swift'
FIXTURES = Path(__file__).resolve().with_name('fixtures') / 'no-direct-launch'
BUILDS = re.compile(r'\bXCUIApplication\s*\((?!\s*bundleIdentifier:\s*"com\.apple\.)')
LAUNCHES = re.compile(r'(?<!\bSelf)\.launch\s*\(\s*\)')


def code_lines(text):
    """The source with block and line comments blanked, line numbers kept (doc prose may name the forbidden call)."""
    text = re.sub(r'/\*.*?\*/', lambda match: '\n' * match.group(0).count('\n'), text, flags=re.S)
    return [re.sub(r'//.*$', '', line) for line in text.splitlines()]


def is_helper(path):
    """True only for the one helper file, by its path from the repo root (a same-named file elsewhere is scanned)."""
    try:
        return Path(path).resolve().relative_to(ROOT).as_posix() == HELPER
    except ValueError:
        return False


def findings(path, text, helper=None):
    if helper is None:
        helper = is_helper(path)
    if helper:
        return []
    found = []
    for number, line in enumerate(code_lines(text), start=1):
        if BUILDS.search(line):
            found.append((path, number, 'builds an XCUIApplication outside the shared launch helper', line.strip()))
        if LAUNCHES.search(line):
            found.append((path, number, 'launches an application outside the shared launch helper', line.strip()))
    return found


def scan(paths):
    found = []
    for base in paths:
        base = Path(base)
        files = [base] if base.is_file() else sorted(base.rglob('*.swift'))
        for path in files:
            found += findings(path, path.read_text(encoding='utf-8'))
    return found


def report(found):
    for path, line, reason, text in found:
        print(f'{path}:{line}: {reason}: {text}')
    if found:
        print(f'  Launch through MsgrLaunch ({HELPER}), which carries the logging mitigation.')


def self_test():
    bad = FIXTURES / 'bad-direct-launch.swift.fixture'
    good = FIXTURES / 'good-helper-launch.swift.fixture'
    helper = FIXTURES / 'helper.swift.fixture'
    bad_found = findings(bad, bad.read_text(encoding='utf-8'), helper=False)
    good_found = findings(good, good.read_text(encoding='utf-8'), helper=False)
    helper_found = findings(helper, helper.read_text(encoding='utf-8'), helper=True)
    same_as_test = findings(helper, helper.read_text(encoding='utf-8'), helper=False)
    # The exemption is the one helper PATH: a same-named file elsewhere under UITests/ is scanned like any test.
    namesake = findings(ROOT / 'UITests' / 'OtherUITests' / 'MsgrLaunch.swift', helper.read_text(encoding='utf-8'))
    real_helper = findings(ROOT / HELPER, helper.read_text(encoding='utf-8'))
    expected = [(5, 'builds'), (5, 'launches'), (13, 'builds'), (15, 'launches'), (20, 'launches')]
    ok = ([(line, reason.split()[0]) for _, line, reason, _ in bad_found] == expected
          and not good_found and not helper_found and len(same_as_test) == 2
          and len(namesake) == 2 and not real_helper)
    if ok:
        print('ok: no-direct-launch flags a direct and a self-built launch and accepts the shared helper')
        return 0
    print('FAIL: no-direct-launch self-test')
    report(bad_found + good_found + helper_found)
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
        print(f'FAIL: {len(found)} direct launch site(s) in UITests/')
        return 1
    print('ok: every UI-test launch goes through the shared launch helper')
    return 0


if __name__ == '__main__':
    sys.exit(main())
