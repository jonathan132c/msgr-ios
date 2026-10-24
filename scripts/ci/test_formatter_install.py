"""Installer refusal and actual gate wiring; the live official archive is checked separately."""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class FormatterInstall(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='formatter install ')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'scripts/ci').mkdir(parents=True)
        shutil.copy2(ROOT / 'scripts/ci/install-swiftformat.sh', self.root / 'scripts/ci')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.tool = self.root / '.build/tools/swiftformat'
        self.tool.parent.mkdir(parents=True)
        self.tool.write_text('existing valid tool')
        self.marker = self.root / 'executed'
        self.path_file = self.root / 'github-path'
        self.env = {**os.environ, 'PATH': str(self.bin) + os.pathsep + os.environ['PATH'],
                    'GITHUB_PATH': str(self.path_file), 'TEST_MARKER': str(self.marker)}
        self.write_tool('curl', 'while [ "$1" != "--output" ]; do shift; done\nprintf corrupt > "$2"\n')

    def write_tool(self, name, text):
        p = self.bin / name
        p.write_text('#!/bin/sh\nset -eu\n' + text)
        p.chmod(0o755)

    def run_installer(self):
        return subprocess.run(['bash', str(self.root / 'scripts/ci/install-swiftformat.sh')],
                              env=self.env, text=True, capture_output=True)

    def assert_preserved(self):
        self.assertEqual(self.tool.read_text(), 'existing valid tool')
        self.assertFalse(self.path_file.exists())
        self.assertEqual(list(self.tool.parent.glob('.swiftformat.*')), [])

    def mock_verified_archive(self, version):
        # Isolate the post-checksum contract. The checksum refusal test uses real shasum.
        self.write_tool('shasum', 'cat >/dev/null\n')
        self.write_tool('unzip', "cat <<'TOOL'\n#!/bin/sh\nprintf ran > \"$TEST_MARKER\"\nprintf '%s\\n' " + version + "\nTOOL\n")

    def test_corrupt_archive_never_executes_and_preserves_existing_tool(self):
        self.write_tool('unzip', 'printf called > "$TEST_MARKER"\nexit 9\n')
        result = self.run_installer()
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn('checksum', result.stderr.lower())
        self.assertFalse(self.marker.exists())
        self.assert_preserved()

    def test_wrong_version_never_promotes_or_exports_path(self):
        self.mock_verified_archive('0.63.1')
        result = self.run_installer()
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn('version mismatch', result.stderr)
        self.assertTrue(self.marker.exists())
        self.assert_preserved()

    def test_verified_version_promotes_and_exports_absolute_path(self):
        self.mock_verified_archive('0.64.0')
        result = self.run_installer()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(os.access(self.tool, os.X_OK))
        self.assertEqual(self.path_file.read_text().strip(), str(self.tool.parent))
        self.assertEqual(list(self.tool.parent.glob('.swiftformat.*')), [])

    def test_hosted_and_local_gate_use_pinned_entrypoint(self):
        workflow = (ROOT / '.github/workflows/claude-quality-gate.yml').read_text()
        self.assertIn('run: make format-check', workflow)
        self.assertNotIn('brew install swiftlint swiftformat', workflow)
        self.assertIn("run: python3 -m unittest discover -s scripts/ci -p 'test_*.py'", workflow)
        for target in ['format', 'format-check', 'gate-checks']:
            dry = subprocess.check_output(['make', '-n', target], cwd=ROOT, text=True)
            self.assertIn('bash scripts/ci/install-swiftformat.sh', dry)
            self.assertIn(str(ROOT / '.build/tools/swiftformat'), dry)
            self.assertLess(dry.index('install-swiftformat.sh'), dry.index(str(ROOT / '.build/tools/swiftformat')))


if __name__ == '__main__':
    unittest.main()
