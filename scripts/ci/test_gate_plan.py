"""Pin the lane's actual commands to the complete Makefile gate, including native isolation."""
import json
import re
import runpy
import shlex
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class GatePlan(unittest.TestCase):
    def test_inventory_preserves_the_make_gate(self):
        rows = json.loads((ROOT / '.claude/gate-plan.json').read_text())['phases']
        self.assertEqual([p['name'] for p in rows], [
            'build', 'gate-checks', 'uitest-prepare', 'uitest-build', 'test',
            'coverage-check', 'uitest', 'framework-check', 'extension-check',
            # MSGR-32.1-IOS: UIDeviceFamily on the built product, then the iPad UI pass.
            'built-plist-check', 'uitest-ipad'])
        self.assertEqual([p['kind'] for p in rows], ['check'] * 4 + ['test'] * 7)
        commands = subprocess.check_output(['make', '-n', 'gate', 'UI_TEST_MODE=narrow'], cwd=ROOT, text=True).replace('\\\n', ' ')
        for row in rows:
            argv = row['argv']
            if argv[0] == 'make':
                self.assertIn(argv[1] + ':', (ROOT / 'Makefile').read_text())
            else:
                self.assertTrue(any(shlex.split(line) == argv for line in commands.splitlines()
                                    if line.startswith(argv[0] + ' ')), row['name'])
        for required in ['swiftlint lint --strict', 'bash scripts/lint-selftest.sh',
                         'swiftformat" --lint .', 'scripts/ci/format-portability.py --self-test',
                         'scripts/ci/format-portability.py\n', 'scripts/check_info_plist.sh App/Info.plist',
                         # MSGR-24.2-IOS: a direct XCUIApplication launch fails the gate.
                         'scripts/ci/no-direct-launch.py --self-test', 'scripts/ci/no-direct-launch.py\n',
                         # MSGR-32.1-IOS: an idiom-based layout fails the gate; the iPad pass runs from the build.
                         'scripts/ci/layout_idiom.py --self-test', 'scripts/ci/layout_idiom.py\n',
                         'scripts/check_built_plist.sh', 'ui-policy-ipad.json',
                         'scripts/ci/coverage.py --report', 'scripts/ci/coverage.py --self-test']:
            self.assertIn(required, commands)
        self.assertLess(commands.index('rm -rf'), commands.index('xcodebuild build-for-testing'))
        self.assertLess(commands.index('xcodebuild test-without-building'),
                        commands.index('check_call_frameworks.py'))
        execution = next(p['argv'] for p in rows if p['name'] == 'uitest')
        self.assertEqual(execution[:5], ['python3', 'scripts/ci/ui-tests.py', '--mode', 'narrow', '--'])
        native = [p['argv'] for p in rows if p['argv'][0] == 'xcodebuild'] + [execution[5:]]
        for key in ['-workspace', '-scheme', '-destination', '-derivedDataPath']:
            self.assertEqual(native[0][native[0].index(key) + 1],
                             native[1][native[1].index(key) + 1])
        self.assertFalse(any(a.startswith(('-only-testing', '-skip-testing')) for a in native[1]))
        result = native[1][native[1].index('-resultBundlePath') + 1]
        prepare = subprocess.check_output(['make', '-n', 'uitest-prepare'], cwd=ROOT, text=True)
        self.assertIn("rm -rf '" + result + "'", prepare)


class UIPolicySelectionTests(unittest.TestCase):
    """The two shared launch paths also exercise behavior outside the Appearance suites."""

    def setUp(self):
        self.select = runpy.run_path(str(ROOT / 'scripts/ci/ui-tests.py'))['select']
        self.policy = json.loads((ROOT / 'scripts/ci/ui-policy.json').read_text())
        self.mandatory = set(self.policy['smoke'] + self.policy['always'])

    def assert_appearance_selection(self, path, *additional):
        selection = self.select(ROOT, self.policy, [('M', path)], 'focused')
        self.assertEqual(selection['mode'], 'focused')
        self.assertNotIn(path, {gap['path'] for gap in selection['coverageGaps']})
        self.assertCountEqual(selection['selected'], self.mandatory | {
            'MsgrUITests/AppearanceSettingUITests',
            'MsgrUITests/AppearanceUITests',
            'MsgrUITests/AppearanceWalkthroughUITests',
            *additional,
        })

    def test_shell_appearance_also_checks_the_chat_palette(self):
        self.assert_appearance_selection(
            'Sources/MsgrAppShell/ShellView+Appearance.swift',
            'MsgrUITests/ChatListUITests/testTokensOnScreenTitleSearchSelectedChipAndFab')

    def test_attachment_pick_also_checks_the_reduce_motion_override(self):
        self.assert_appearance_selection(
            'Sources/MsgrAppShell/UITestLaunchMode+AttachmentPick.swift',
            'MsgrUITests/ChatListTypingUITests/testUnderReduceMotionTheDotsStayStillForTwoSeconds')

    def test_appearance_settings_keeps_appearance_selection(self):
        self.assert_appearance_selection('Sources/MsgrAppShell/SettingsTab+Appearance.swift')


class UIDestinations(unittest.TestCase):
    """MSGR-32.11-IOS: no UI destination is an iPhone Duo (the simulator boots folded and simctl cannot unfold it), and
    the iPad pass runs IPad*UITests on the iPad Pro 11-inch (M4) only. The Duo's two window sizes are measured by
    DuoShellLayoutTests under `swift test`; the unfolded-Duo run on a simulator is a manual check."""

    IPAD = 'platform=iOS Simulator,name=iPad Pro 11-inch (M4),OS=26.0'
    # A DESTINATION-shaped Duo: a destination argument, a `name=` specifier or a simulator variable. A comment that
    # says an iPhone Duo is compact folded is prose, not a destination.
    DUO_DESTINATION = re.compile(
        r"-destination[^\n]*Duo|name=[^,'\"\n]*Duo|SIMULATOR\s*\??=[^\n]*Duo", re.IGNORECASE)

    @staticmethod
    def make_n(*args):
        out = subprocess.check_output(['make', '-n', *args], cwd=ROOT, text=True)
        return out.replace('\\\n', ' ')

    @staticmethod
    def destinations(commands):
        found = []
        for line in commands.splitlines():
            if 'xcodebuild' not in line:
                continue
            argv = shlex.split(line)
            found += [argv[i + 1] for i, arg in enumerate(argv[:-1]) if arg == '-destination']
        return found

    def test_ipad_pass_runs_only_on_the_ipad_pro_m4(self):
        commands = self.make_n('uitest-ipad')
        self.assertEqual(self.destinations(commands), [self.IPAD])
        self.assertIn('--policy scripts/ci/ui-policy-ipad.json', commands)
        policy = json.loads((ROOT / 'scripts/ci/ui-policy-ipad.json').read_text())
        tests = policy['smoke'] + policy['always'] + [t for f in policy['features'] for t in f['tests']]
        self.assertTrue(tests)
        self.assertTrue(all(t.startswith('MsgrUITests/IPad') for t in tests), tests)

    def test_no_ui_destination_names_an_iphone_duo(self):
        for commands in (self.make_n('gate', 'UI_TEST_MODE=narrow'), self.make_n('uitest-ipad')):
            self.assertTrue(self.destinations(commands))
            self.assertEqual([d for d in self.destinations(commands) if 'Duo' in d], [])
            self.assertIsNone(self.DUO_DESTINATION.search(commands))
        scanned = [ROOT / 'Makefile'] + sorted(
            p for p in (ROOT / 'scripts/ci').rglob('*')
            if p.is_file() and 'fixtures' not in p.parts and '__pycache__' not in p.parts
            and p.name != Path(__file__).name)
        for path in scanned:
            match = self.DUO_DESTINATION.search(path.read_text(errors='replace'))
            self.assertIsNone(match, f'{path.relative_to(ROOT)}: {match and match.group(0)}')

    def test_the_duo_check_can_go_red(self):
        """The same detectors flag a Duo destination, so the two tests above cannot pass vacuously."""
        commands = self.make_n('uitest-ipad', 'IPAD_SIMULATOR=iPhone Duo')
        self.assertTrue(any('Duo' in d for d in self.destinations(commands)))
        self.assertIsNotNone(self.DUO_DESTINATION.search(commands))
        self.assertIsNotNone(self.DUO_DESTINATION.search("IPAD_SIMULATOR ?= iPhone Duo"))
        self.assertNotEqual(self.destinations(commands), [self.IPAD])


if __name__ == '__main__':
    unittest.main()
