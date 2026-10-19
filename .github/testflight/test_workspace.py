"""Pin the app resolver's graph and the active entry points that select it."""
import json
import unittest
from pathlib import Path
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[2]
WORKSPACE = ROOT / "xcode/Msgr.xcworkspace"


class AppWorkspace(unittest.TestCase):
    def test_reference_uses_xcode_group_relative_semantics(self):
        reference = ElementTree.parse(WORKSPACE / "contents.xcworkspacedata").find("FileRef")
        self.assertEqual(reference.attrib["location"], "group:../Msgr.xcodeproj")
        target = WORKSPACE.parent / reference.attrib["location"].removeprefix("group:")
        self.assertEqual(target.resolve(), ROOT / "Msgr.xcodeproj")

    def test_distinct_graphs_preserve_exact_shared_and_webrtc_pins(self):
        def pins(path):
            rows = json.loads(path.read_text())["pins"]
            self.assertEqual(len(rows), len({row["identity"] for row in rows}))
            return {row["identity"]: row for row in rows}

        host = pins(ROOT / "Package.resolved")
        app = pins(WORKSPACE / "xcshareddata/swiftpm/Package.resolved")
        self.assertEqual(set(host), {"grdb.swift", "libsignal-client-swift"})
        self.assertEqual(set(app), set(host) | {"webrtc"})
        expected = {
            "grdb.swift": ("3.0.0", "46098847eeabdb008f238bef5750a8e64097b6ed"),
            "libsignal-client-swift": ("0.105.0", "9349136f50ad8315e0ef1ef53855be4e6db46e6b"),
            "webrtc": ("125.0.0", "b4f5a90c887bde68512b8f1a6d684b27b5597b76"),
        }
        for name, (version, revision) in expected.items():
            self.assertEqual(app[name]["state"], {"version": version, "revision": revision})
        for name in host:
            self.assertEqual(host[name], app[name])

    def test_active_app_commands_select_the_workspace(self):
        for name in ("Makefile", ".github/workflows/claude-quality-gate.yml",
                     "scripts/check_info_plist.sh", ".claude/skills/quality-gate/SKILL.md"):
            with self.subTest(entrypoint=name):
                text = (ROOT / name).read_text()
                self.assertIn("-workspace xcode/Msgr.xcworkspace -scheme Msgr", text)
                self.assertNotIn("-project Msgr.xcodeproj", text)
        release = (ROOT / ".github/workflows/testflight.yml").read_text()
        self.assertIn("WORKSPACE: xcode/Msgr.xcworkspace", release)
        self.assertIn('-workspace "$WORKSPACE" -scheme "$SCHEME"', release)
        self.assertNotIn('-project "$PROJECT"', release)


if __name__ == "__main__":
    unittest.main()
