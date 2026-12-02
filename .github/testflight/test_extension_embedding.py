"""MSGR-4.21-IOS: the Notification Service Extension is checked as EMBEDDED in every built app that ships or is gated.

Pins the wiring of scripts/check_extension_embedded.sh (structure only: the CI job that runs this has no plutil):
the local gate checks the product its UI tests just built, the CI `app-build` job and the TestFlight archive check
theirs before anything is exported, and project.yml embeds the extension in the app target.
"""
import json
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CHECK = "sh scripts/check_extension_embedded.sh"


class ExtensionEmbedding(unittest.TestCase):
    def test_local_gate_checks_the_product_its_ui_tests_just_built(self):
        recipe = subprocess.check_output(
            ["make", "--no-print-directory", "-n", "uitest", "DERIVED_DATA=.build/extension-signal"],
            cwd=ROOT, text=True)
        command = f"{CHECK} '.build/extension-signal/Build/Products/Debug-iphonesimulator/Msgr.app'"
        self.assertIn(command, recipe)
        self.assertLess(recipe.index("xcodebuild test-without-building"), recipe.index(command))

    def test_simulator_ci_checks_the_same_explicit_product(self):
        ci = (ROOT / ".github/workflows/claude-quality-gate.yml").read_text()
        job = ci.split("\n  app-build:\n", 1)[1].split("\n  build:\n", 1)[0]
        command = f"{CHECK} build/SimulatorDerivedData/Build/Products/Debug-iphonesimulator/Msgr.app"
        self.assertIn(command, job)
        self.assertLess(job.index("xcodebuild build-for-testing"), job.index(command))

    def test_archive_ci_checks_the_actual_product_before_export(self):
        ci = (ROOT / ".github/workflows/testflight.yml").read_text()
        command = f'{CHECK} "$RUNNER_TEMP/app.xcarchive/Products/Applications/Msgr.app"'
        self.assertIn(command, ci)
        self.assertLess(ci.index("xcodebuild archive"), ci.index(command))
        self.assertLess(ci.index(command), ci.index("xcodebuild -exportArchive"))

    def test_the_archive_is_its_own_gate_leg_not_the_cheap_checks(self):
        # `make gate` runs archive-check as its own leg, never inside gate-checks; archive-check skips (never fails)
        # without xcodegen / xcodebuild, like every tool-backed leg. The lane's gate plan does NOT run it: the Release
        # archive is the nightly TestFlight workflow's job (test_archive_ci_checks_the_actual_product_before_export).
        makefile = (ROOT / "Makefile").read_text()
        gate = makefile.split("\ngate: ", 1)[1].split("\n\n", 1)[0]
        self.assertIn("$(MAKE) --no-print-directory archive-check", gate)
        checks = makefile.split("\ngate-checks:\n", 1)[1].split("\n\n", 1)[0]
        self.assertNotIn("archive", checks)
        guard = makefile.split("\narchive-check:\n", 1)[1].split("\n\n", 1)[0]
        self.assertIn("command -v xcodegen", guard)
        self.assertIn("command -v xcodebuild", guard)
        self.assertIn("$(MAKE) --no-print-directory archive-run", guard)
        self.assertIn('echo "skip:', guard)
        plan = (ROOT / ".claude/gate-plan.json").read_text()
        self.assertNotIn('"name": "archive-check"', plan)
        # The nightly runs the Release archive check in its own job, so a red regression (which skips `upload`) can't
        # skip it; archive-run fails, never skips, without xcodegen / xcodebuild.
        nightly = (ROOT / ".github/workflows/testflight.yml").read_text()
        job = nightly.split("\n  archive-check:\n", 1)[1].split("\n\n", 1)[0]
        self.assertIn("needs: version\n", job)
        self.assertIn("run: make archive-run", job)
        # ...and every lane gate still checks the simulator product its UI tests just built.
        phases = [p["argv"] for p in json.loads(plan)["phases"]]
        self.assertIn(["make", "extension-check"], phases)

    def test_the_gate_archives_like_testflight_and_checks_the_archived_app(self):
        # AC7: the gate's archive-check leg runs the TestFlight archive itself — same workspace, scheme,
        # configuration and destination, signing off, in its own DerivedData — then the same embedding check on the
        # archived app.
        recipe = subprocess.check_output(
            ["make", "--no-print-directory", "-n", "archive-run", "ARCHIVE_PATH=.build/archive-signal/app.xcarchive"],
            cwd=ROOT, text=True).replace("\\\n", " ")
        archive = next(line for line in recipe.splitlines() if "xcodebuild archive" in line)
        ci = (ROOT / ".github/workflows/testflight.yml").read_text()
        for flag in ('-workspace', '-scheme', '-configuration Release', "-destination 'generic/platform=iOS'",
                     '-skipPackagePluginValidation', '-skipMacroValidation'):
            self.assertIn(flag, archive)
            self.assertIn(flag, ci)
        self.assertIn("-archivePath '.build/archive-signal/app.xcarchive'", archive)
        self.assertIn("-derivedDataPath '.build/ArchiveDerivedData'", archive)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", archive)
        command = f"{CHECK} '.build/archive-signal/app.xcarchive/Products/Applications/Msgr.app'"
        self.assertIn(command, recipe)
        self.assertLess(recipe.index("xcodebuild archive"), recipe.index(command))

    def test_the_app_target_embeds_the_extension_target(self):
        spec = (ROOT / "project.yml").read_text()
        app = spec.split("\n  Msgr:\n", 1)[1].split("\n  MsgrCalls:\n", 1)[0]
        self.assertIn("- target: NotificationService", app)
        extension = spec.split("\n  NotificationService:\n", 1)[1].split("\n  MsgrAppTests:\n", 1)[0]
        self.assertIn("type: app-extension", extension)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.jonathanecole.msgr.NotificationService", extension)
        self.assertIn("NSExtensionPointIdentifier: com.apple.usernotifications.service", extension)

    def test_both_targets_share_the_app_group_and_keychain_group(self):
        spec = (ROOT / "project.yml").read_text()
        for target, end in (("Msgr", "MsgrCalls"), ("NotificationService", "MsgrAppTests")):
            body = spec.split(f"\n  {target}:\n", 1)[1].split(f"\n  {end}:\n", 1)[0]
            self.assertIn("- group.com.jonathanecole.msgr", body, target)
            self.assertIn("- $(AppIdentifierPrefix)com.jonathanecole.msgr.shared\n", body, target)
        # The app's own keychain group (the secure-backup keys) is app-only: listed first by the app, never by the
        # extension.
        app = spec.split("\n  Msgr:\n", 1)[1].split("\n  MsgrCalls:\n", 1)[0]
        groups = app.split("keychain-access-groups:\n", 1)[1]
        self.assertTrue(groups.lstrip().startswith("- $(AppIdentifierPrefix)com.jonathanecole.msgr\n"), groups)
        extension = spec.split("\n  NotificationService:\n", 1)[1].split("\n  MsgrAppTests:\n", 1)[0]
        self.assertNotIn("- $(AppIdentifierPrefix)com.jonathanecole.msgr\n", extension)

    def test_the_app_target_embeds_the_share_extension_with_only_the_shared_keychain_group(self):
        # MSGR-28.4-IOS: the share extension ships in the same app (PlugIns/ShareExtension.appex), with the App Group
        # and ONLY the shared keychain group — never the app's own, where the secure-backup keys live.
        spec = (ROOT / "project.yml").read_text()
        app = spec.split("\n  Msgr:\n", 1)[1].split("\n  MsgrCalls:\n", 1)[0]
        self.assertIn("- target: ShareExtension", app)
        self.assertIn("MsgrShareExtension", app)
        share = spec.split("\n  ShareExtension:\n", 1)[1].split("\nschemes:\n", 1)[0]
        self.assertIn("type: app-extension", share)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.jonathanecole.msgr.ShareExtension", share)
        self.assertIn("NSExtensionPointIdentifier: com.apple.share-services", share)
        self.assertNotIn("TRUEPREDICATE", share)
        self.assertIn("- group.com.jonathanecole.msgr", share)
        self.assertIn("- $(AppIdentifierPrefix)com.jonathanecole.msgr.shared\n", share)
        self.assertNotIn("- $(AppIdentifierPrefix)com.jonathanecole.msgr\n", share)
        self.assertIn("products: [MsgrShareExtension]", share)
        self.assertNotIn("MsgrAppShell", share.split("dependencies:", 1)[1].split("entitlements:", 1)[0])
        check = (ROOT / "scripts/check_extension_embedded.sh").read_text()
        self.assertIn("check_appex ShareExtension com.apple.share-services", check)

    def test_plist_check_covers_the_extension(self):
        recipe = subprocess.check_output(["make", "--no-print-directory", "-n", "plist-check"], cwd=ROOT, text=True)
        self.assertIn("sh scripts/check_extension_plist.sh", recipe)


if __name__ == "__main__":
    unittest.main()
