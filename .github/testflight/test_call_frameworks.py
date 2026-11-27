"""Exercise required-load parsing, bundle containment, architectures, and gate signals."""
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path

import check_call_frameworks as frameworks

FIXTURES = Path(__file__).with_name("fixtures") / "call-frameworks"
ROOT = Path(__file__).resolve().parents[2]


def commands(loads=(), paths=()):
    rows = []
    for index, (kind, name) in enumerate(loads):
        rows.append(f"Load command {index}\n          cmd {kind}\n      cmdsize 64\n         name {name} (offset 24)\n")
    for path in paths:
        rows.append(f"Load command 20\n          cmd LC_RPATH\n      cmdsize 40\n         path {path} (offset 12)\n")
    return "".join(rows)


class CallFrameworks(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.app = Path(self.folder.name) / "Msgr.app"
        self.app.mkdir()
        (self.app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Msgr"}))
        self.main = self.app / "Msgr"
        self.calls = self.app / "Frameworks/MsgrCalls.framework/MsgrCalls"
        self.web = self.app / "Frameworks/WebRTC.framework/WebRTC"
        self.debug = self.app / "Msgr.debug.dylib"
        for binary in (self.main, self.calls, self.web, self.debug):
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.touch()
        self.loads = {
            "Msgr": commands([("LC_LOAD_DYLIB", "@rpath/MsgrCalls.framework/MsgrCalls")],
                             ["@executable_path/Frameworks"]),
            "MsgrCalls": commands([("LC_ID_DYLIB", "@rpath/MsgrCalls.framework/MsgrCalls"),
                                    ("LC_LOAD_DYLIB", "@rpath/WebRTC.framework/WebRTC")]),
            "WebRTC": commands([("LC_ID_DYLIB", "@rpath/WebRTC.framework/WebRTC")]),
            "Msgr.debug.dylib": commands([("LC_LOAD_DYLIB", "@rpath/MsgrCalls.framework/MsgrCalls")]),
        }
        self.archs = {}

    def inspect(self, *args):
        if args[0] == "lipo":
            return self.archs.get(Path(args[-1]).name, "arm64 x86_64")
        return self.loads[Path(args[-1]).name]

    def check(self):
        return frameworks.check(self.app, self.inspect)

    def test_release_edges_in_every_app_architecture(self):
        self.assertEqual(len(self.check()), 4)

    def test_actual_captured_commands_preserve_required_weak_and_identity(self):
        text = (FIXTURES / 'MsgrCalls.txt').read_text()
        deps, paths = frameworks.load_commands(text)
        self.assertIn(("LC_LOAD_DYLIB", "@rpath/WebRTC.framework/WebRTC"), deps)
        self.assertIn(("LC_ID_DYLIB", "@rpath/MsgrCalls.framework/MsgrCalls"), deps)
        self.assertIn(("LC_LOAD_WEAK_DYLIB", "/System/Library/Frameworks/UIKit.framework/UIKit"), deps)
        self.assertIn("@executable_path/Frameworks", paths)

    def test_known_debug_image_inherits_main_runpaths(self):
        self.loads['Msgr'] = commands([('LC_LOAD_DYLIB', '@rpath/Msgr.debug.dylib')],
                                      ['@executable_path', '@executable_path/Frameworks'])
        self.assertEqual(len(self.check()), 6)

    def test_captured_debug_loads_match_known_chain(self):
        capture = FIXTURES
        for name in self.loads:
            self.loads[name] = (capture / (name + '.txt')).read_text()
        self.archs['Msgr'] = 'arm64'
        self.assertEqual(len(self.check()), 3)

    def test_mixed_direct_and_debug_shape_cannot_ignore_missing_debug_image(self):
        self.debug.unlink()
        self.loads['Msgr'] = commands([('LC_LOAD_DYLIB', '@rpath/MsgrCalls.framework/MsgrCalls'),
                                      ('LC_LOAD_DYLIB', '@rpath/Msgr.debug.dylib')],
                                      ['@executable_path', '@executable_path/Frameworks'])
        with self.assertRaisesRegex(ValueError, 'mixed or ambiguous'):
            self.check()

    def test_missing_runtime_is_red(self):
        self.web.unlink()
        with self.assertRaisesRegex(ValueError, 'Required embedded binary missing'):
            self.check()

    def test_required_edge_cannot_be_a_weak_load_or_own_identity(self):
        for kind in ('LC_LOAD_WEAK_DYLIB', 'LC_ID_DYLIB'):
            with self.subTest(kind=kind):
                self.loads['MsgrCalls'] = commands([(kind, '@rpath/WebRTC.framework/WebRTC')])
                with self.assertRaisesRegex(ValueError, 'REQUIRED WebRTC load'):
                    self.check()

    def test_missing_app_architecture_is_red(self):
        self.archs['WebRTC'] = 'arm64'
        with self.assertRaisesRegex(ValueError, 'Missing app architectures'):
            self.check()

    def test_loader_and_executable_relative_runpaths(self):
        self.loads['MsgrCalls'] = commands([('LC_LOAD_DYLIB', '@loader_path/../WebRTC.framework/WebRTC')])
        self.assertEqual(len(self.check()), 4)

    def test_unsupported_runpath_is_explicit(self):
        self.loads['Msgr'] = commands([('LC_LOAD_DYLIB', '@rpath/MsgrCalls.framework/MsgrCalls')],
                                      ['@rpath/Frameworks'])
        with self.assertRaisesRegex(ValueError, 'Unsupported runtime path'):
            self.check()

    def test_external_build_output_cannot_satisfy_load(self):
        external = Path(self.folder.name) / 'build'
        p = external / 'WebRTC.framework/WebRTC'
        p.parent.mkdir(parents=True)
        p.touch()
        self.loads['MsgrCalls'] = commands([('LC_LOAD_DYLIB', '@rpath/WebRTC.framework/WebRTC')],
                                           [str(external)])
        with self.assertRaisesRegex(ValueError, 'escapes app bundle'):
            self.check()

    def test_symlink_escape_is_red(self):
        external = Path(self.folder.name) / 'external'
        external.touch()
        self.web.unlink()
        self.web.symlink_to(external)
        with self.assertRaisesRegex(ValueError, 'escapes app bundle'):
            self.check()

    def test_absent_product_never_discovers_a_stale_app(self):
        with self.assertRaises(FileNotFoundError):
            frameworks.check(self.app / 'missing.app', self.inspect)


    def test_local_gate_checks_the_product_its_ui_tests_just_built(self):
        recipe = subprocess.check_output(
            ['make', '--no-print-directory', '-n', 'uitest', 'DERIVED_DATA=.build/framework-signal'],
            cwd=ROOT, text=True)
        self.assertIn("-derivedDataPath '.build/framework-signal'", recipe)
        self.assertIn("python3 .github/testflight/check_call_frameworks.py '.build/framework-signal/Build/Products/Debug-iphonesimulator/Msgr.app'", recipe)
        self.assertLess(recipe.index('xcodebuild test-without-building'), recipe.index('check_call_frameworks.py'))

    def test_simulator_ci_checks_the_same_explicit_product(self):
        ci = (ROOT / '.github/workflows/claude-quality-gate.yml').read_text()
        job = ci.split('\n  app-build:\n', 1)[1].split('\n  build:\n', 1)[0]
        self.assertIn('-derivedDataPath build/SimulatorDerivedData', job)
        self.assertIn('python3 .github/testflight/check_call_frameworks.py build/SimulatorDerivedData/Build/Products/Debug-iphonesimulator/Msgr.app', job)
        self.assertLess(job.index('xcodebuild build-for-testing'), job.index('check_call_frameworks.py'))

    def test_archive_ci_checks_the_actual_product_before_export(self):
        ci = (ROOT / '.github/workflows/testflight.yml').read_text()
        command = 'python3 .github/testflight/check_call_frameworks.py "$RUNNER_TEMP/app.xcarchive/Products/Applications/Msgr.app"'
        self.assertIn(command, ci)
        self.assertLess(ci.index('xcodebuild archive'), ci.index(command))
        self.assertLess(ci.index(command), ci.index('xcodebuild -exportArchive'))


if __name__ == '__main__':
    unittest.main()
