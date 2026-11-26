"""Pin release identities, actual archive verification, and the workflow that consumes them."""
import importlib.util
import json
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("release_version", Path(__file__).with_name("version.py"))
release = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(release)


class ReleaseTests(unittest.TestCase):
    def plan(self, run="15", attempt="1", **inputs):
        return release.plan(dict(GITHUB_RUN_NUMBER=run, GITHUB_RUN_ATTEMPT=attempt, **inputs), ROOT / "project.yml")

    def test_fresh_train_for_each_run_and_retry(self):
        self.assertEqual(self.plan(), {"mode": "upload", "app_version": "0.15.1", "build_number": "15.1"})
        self.assertEqual(self.plan(attempt="2")["app_version"], "0.15.2")
        self.assertLess(tuple(map(int, self.plan(run="14", attempt="99")["app_version"].split("."))),
                        tuple(map(int, self.plan()["app_version"].split("."))))

    def test_refuse_missing_invalid_and_exhausted_counters(self):
        for run in ("", "0", "01", "-1", "1.2", "10000", "1;echo bad", " 15"):
            with self.subTest(run=run), self.assertRaises(ValueError):
                self.plan(run=run)
        for attempt in ("", "0", "01", "-1", "100", "1\n", " 1", "$(date)"):
            with self.subTest(attempt=attempt), self.assertRaises(ValueError):
                self.plan(attempt=attempt)

    def test_existing_release_is_forwarded_exactly(self):
        for build in ("14", "15.2", "1234.99.99"):
            self.assertEqual(self.plan(run="", attempt="", INPUT_APP_VERSION="0.1.0", INPUT_BUILD_NUMBER=build),
                             {"mode": "distribute", "app_version": "0.1.0", "build_number": build})

    def test_distribution_inputs_fail_closed(self):
        for values in ({"INPUT_APP_VERSION": "0.1.0"}, {"INPUT_BUILD_NUMBER": "14"},
                       {"INPUT_APP_VERSION": "0.1.0", "INPUT_BUILD_NUMBER": "latest"},
                       {"INPUT_APP_VERSION": "0.1", "INPUT_BUILD_NUMBER": "14"},
                       {"INPUT_APP_VERSION": "0.1.0", "INPUT_BUILD_NUMBER": "0014"},
                       {"INPUT_APP_VERSION": "0.1.0\n", "INPUT_BUILD_NUMBER": "14"}):
            with self.subTest(values=values), self.assertRaises(ValueError):
                self.plan(**values)

    def test_planner_cli_writes_only_a_valid_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "output"
            env = {"GITHUB_OUTPUT": str(output), "GITHUB_RUN_NUMBER": "15", "GITHUB_RUN_ATTEMPT": "2"}
            argv = ["python3", str(Path(__file__).with_name("version.py")), "plan", "--project", str(ROOT / "project.yml")]
            # Preserve PATH for portable subprocess discovery, without inheriting release inputs.
            import os
            env["PATH"] = os.environ["PATH"]
            subprocess.run(argv, env=env, check=True, capture_output=True)
            self.assertIn("app_version=0.15.2\nbuild_number=15.2\n", output.read_text())
            output.unlink()
            env["INPUT_APP_VERSION"] = "0.1.0"
            result = subprocess.run(argv, env=env, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(output.exists(), "refused input must not publish usable outputs")

    def test_verify_actual_archive_and_signed_app_plists(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp)
            app = archive / "Products" / "Applications" / "Msgr.app"
            app.mkdir(parents=True)
            identity = {"CFBundleShortVersionString": "0.15.1", "CFBundleVersion": "15.1"}
            metadata = dict(identity, ApplicationPath="Applications/Msgr.app")
            bundle = dict(identity, CFBundleIdentifier="com.jonathanecole.msgr")

            def write():
                (archive / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": metadata}))
                (app / "Info.plist").write_bytes(plistlib.dumps(bundle))

            write()
            release.verify(archive, "0.15.1", "15.1")
            for target, key, bad in ((metadata, "CFBundleShortVersionString", "0.1.0"),
                                     (bundle, "CFBundleShortVersionString", "0.1.0"),
                                     (metadata, "CFBundleVersion", "15"),
                                     (bundle, "CFBundleVersion", "15"),
                                     (bundle, "CFBundleIdentifier", "com.other.app")):
                original = target[key]
                target[key] = bad
                write()
                with self.subTest(key=key, bad=bad), self.assertRaises(ValueError):
                    release.verify(archive, "0.15.1", "15.1")
                target[key] = original

    def test_workflow_consumes_the_planned_values(self):
        # Ruby/Psych is present on both CI runner types; avoid a Python YAML dependency.
        result = subprocess.run(["ruby", "-ryaml", "-rjson", "-e",
                                 "puts JSON.generate(YAML.load_file(ARGV[0]))",
                                 str(ROOT / ".github/workflows/testflight.yml")],
                                check=True, capture_output=True, text=True)
        jobs = json.loads(result.stdout)["jobs"]
        with (ROOT / ".github/testflight/ExportOptions.plist").open("rb") as handle:
            self.assertIs(plistlib.load(handle)["manageAppVersionAndBuildNumber"], False)
        planner = jobs["version"]
        self.assertEqual(planner["steps"][1]["run"], "python3 .github/testflight/version.py plan")
        self.assertEqual(planner["steps"][1]["env"], {
            "INPUT_BUILD_NUMBER": "${{ inputs.build_number }}", "INPUT_APP_VERSION": "${{ inputs.app_version }}"})
        upload = jobs["upload"]
        # MSGR-17.9-IOS: the unit suite, the non-UI security legs and the gate's release-config leg gate the upload;
        # a red unit-tests, release-checks or release-config job skips it (no always()/!cancelled()).
        self.assertEqual(upload["needs"], ["version", "unit-tests", "release-checks", "release-config"])
        self.assertNotIn("regression", jobs)
        for name in ("unit-tests", "release-checks", "release-config"):
            self.assertEqual(jobs[name]["needs"], "version")
            self.assertIn("needs.version.outputs.mode == 'upload'", jobs[name]["if"])
        self.assertIn("needs.version.outputs.mode == 'upload'", upload["if"])
        self.assertNotIn("always()", upload["if"])
        self.assertNotIn("cancelled()", upload["if"])
        upload_plan = next(s for s in upload["steps"] if s.get("id") == "version")
        self.assertEqual(upload_plan["run"], "python3 .github/testflight/version.py plan")
        for name in ("app_version", "build_number"):
            self.assertEqual(upload["outputs"][name], "${{ steps.version.outputs." + name + " }}")
        commands = [s.get("run", "") for s in upload["steps"]]
        archive = next(i for i, text in enumerate(commands) if "xcodebuild archive" in text)
        check = next(i for i, text in enumerate(commands) if "version.py verify" in text)
        export = next(i for i, text in enumerate(commands) if "xcodebuild -exportArchive" in text)
        self.assertLess(archive, check)
        self.assertLess(check, export)
        self.assertIn('CURRENT_PROJECT_VERSION="$BUILD_NUMBER" MARKETING_VERSION="$APP_VERSION"', commands[archive])
        self.assertIn('--app-version "$APP_VERSION" --build-number "$BUILD_NUMBER"', commands[check])
        # MSGR-17.9-IOS AC2: the upload step reports the uploaded build number, only after the export succeeded.
        exported = commands[export]
        report = 'echo "Uploaded build ${BUILD_NUMBER} (version ${APP_VERSION}) to TestFlight"'
        self.assertIn(report, exported)
        self.assertLess(exported.index("xcodebuild -exportArchive"), exported.index(report))
        for step in (upload["steps"][archive], upload["steps"][check], upload["steps"][export]):
            self.assertEqual(step["env"]["APP_VERSION"], "${{ steps.version.outputs.app_version }}")
            self.assertEqual(step["env"]["BUILD_NUMBER"], "${{ steps.version.outputs.build_number }}")
        for name, variable in (("app_version", "APP_VERSION"), ("build_number", "BUILD_NUMBER")):
            self.assertEqual(jobs["distribute"]["env"][variable],
                             "${{ needs.version.outputs.mode == 'distribute' && needs.version.outputs."
                             + name + " || needs.upload.outputs." + name + " }}")
        self.assertEqual(jobs["distribute"]["needs"], ["version", "upload"])
        self.assertIn("needs.version.result == 'success'", jobs["distribute"]["if"])
        self.assertIn("needs.version.outputs.mode == 'distribute'", jobs["distribute"]["if"])
        gate = subprocess.run(["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.load_file(ARGV[0]))",
                               str(ROOT / ".github/workflows/claude-quality-gate.yml")],
                              check=True, capture_output=True, text=True)
        gate_jobs = json.loads(gate.stdout)["jobs"]
        self.assertIn("release-config", gate_jobs["build"]["needs"])
        self.assertIn("unittest discover", gate_jobs["release-config"]["steps"][1]["run"])
        self.assertIn("check.rb", gate_jobs["release-config"]["steps"][2]["run"])
