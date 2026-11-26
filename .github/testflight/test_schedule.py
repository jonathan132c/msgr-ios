"""MSGR-17.4-IOS / MSGR-17.9-IOS: pin the nightly TestFlight schedule and what the nightly runs.

The scheduled run of testflight.yml is the nightly TestFlight build on `main`. Since MSGR-17.9-IOS it runs NO UI
tests: no job calls the quality gate (whose simulator job runs XCUITest in full mode for any non-PR event), and no step
runs `xcodebuild test`, `ui-tests.py`, a simulator destination or a UI-running `make` target. Its test gate is the unit
suite (`unit-tests`: `swift build` + `make test`) and the quality gate's non-UI security legs (`release-checks`) and
its release-config leg (`release-config`: this directory's tests and check.rb), all of which `upload` needs with no
status function in its condition. The separate full UI nightly (`ui-regression-nightly.yml`) is unchanged and pinned
by test_ui_nightly.py. `release-config` runs this file, so losing the schedule or re-adding a UI leg to the TestFlight
nightly fails CI. Whether GitHub has the workflow ENABLED, and what a triggered run's job list and logs show, is remote
state: docs/manual-tests.md "MSGR-17.9-IOS" records that observation.
"""
import copy
import json
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/testflight.yml"
GATE_REF = "./.github/workflows/claude-quality-gate.yml"
# Five cron fields, each a number, `*`, a list, a range or a step.
CRON = re.compile(r"^\s*(\S+\s+){4}\S+\s*$")
# Any of these in a nightly step means a UI (XCUITest) run on a simulator destination.
UI_MARKERS = ("xcodebuild test", "ui-tests.py", "platform=iOS Simulator", "test-without-building")
# Makefile targets that run XCUITest on a simulator (their recipes, not the workflow, carry the markers above).
UI_MAKE_TARGETS = {"gate", "uitest", "uitest-build", "uitest-run", "ui-full", "regressions", "uitest-regressions"}
# One `make` invocation: its arguments up to the next shell separator.
MAKE_CALL = re.compile(r"\bmake\b([^;&|\n]*)")
# Any job-status function in an `if:` changes when the job runs; `upload` must run only on its needs' success.
STATUS_FUNCTION = re.compile(r"\b(always|cancelled|failure|success)\s*\(")
# The quality gate's non-UI security-posture legs `release-checks` must run before anything is uploaded.
RELEASE_LEGS = ("swiftlint lint --strict", "bash scripts/lint-selftest.sh", "make format-check",
                "make format-portability", "sh scripts/check_info_plist.sh App/Info.plist",
                "sh scripts/check_extension_plist.sh")
# The quality gate's release-config leg (release identity, workflow wiring, TestFlight distribution) `upload` needs.
RELEASE_CONFIG_LEGS = ("unittest discover -s .github/testflight", "ruby .github/testflight/check.rb")


def ui_make_targets(text):
    """The UI-running Makefile targets any `make` call in `text` names (flags and VAR=value ignored)."""
    targets = set()
    for call in MAKE_CALL.finditer(text):
        targets |= {token for token in call.group(1).split() if token in UI_MAKE_TARGETS}
    return sorted(targets)


def load(text):
    """Parse workflow YAML with Ruby/Psych (present on both CI runner types; no Python YAML dependency)."""
    result = subprocess.run(["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.load($stdin.read))"],
                            input=text, check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


def triggers(workflow):
    # YAML 1.1 reads the bare key `on` as boolean true; Psych keeps that, so accept either spelling.
    found = workflow.get("on", workflow.get("true"))
    if not isinstance(found, dict):
        raise ValueError("workflow has no trigger map")
    return found


def schedule_problems(text):
    """Every reason the workflow would not run nightly from the default branch (empty = configured)."""
    try:
        on = triggers(load(text))
    except ValueError as error:
        return [str(error)]
    entries = on.get("schedule")
    if not isinstance(entries, list) or not entries:
        return ["no schedule trigger"]
    crons = [entry.get("cron") if isinstance(entry, dict) else entry for entry in entries]
    problems = [f"invalid cron {cron!r}" for cron in crons if not CRON.match(str(cron or ""))]
    if "workflow_dispatch" not in on:
        problems.append("no workflow_dispatch trigger (the canary cannot be dispatched)")
    return problems


def nightly_problems(nightly):
    """Every reason the nightly would run a UI test or would not gate on the unit suite (empty = unit-only)."""
    problems = []
    jobs = nightly.get("jobs") or {}
    for name, job in jobs.items():
        if job.get("uses") == GATE_REF:
            problems.append(f"job {name!r} calls the quality gate (its simulator job runs XCUITest)")
        for step in job.get("steps") or []:
            text = f"{step.get('run', '')} {step.get('uses', '')}"
            problems += [f"job {name!r} runs {marker!r}" for marker in UI_MARKERS if marker in text]
            problems += [f"job {name!r} runs `make {target}`" for target in ui_make_targets(text)]
    unit = jobs.get("unit-tests") or {}
    runs = [step.get("run", "") for step in unit.get("steps") or []]
    if "swift build" not in runs or "make test" not in runs:
        problems.append("no unit-tests job running `swift build` and `make test`")
    checks = " ".join(step.get("run", "") for step in (jobs.get("release-checks") or {}).get("steps") or [])
    problems += [f"release-checks does not run {leg!r}" for leg in RELEASE_LEGS if leg not in checks]
    config = " ".join(step.get("run", "") for step in (jobs.get("release-config") or {}).get("steps") or [])
    problems += [f"release-config does not run {leg!r}" for leg in RELEASE_CONFIG_LEGS if leg not in config]
    upload = jobs.get("upload") or {}
    needs = upload.get("needs") or []
    for job in ("unit-tests", "release-checks", "release-config"):
        if job not in ([needs] if isinstance(needs, str) else needs):
            problems.append(f"upload does not need {job}")
    if STATUS_FUNCTION.search(str(upload.get("if", ""))):
        problems.append("upload's condition uses a status function (it could run after a failed need)")
    return problems


class NightlySchedule(unittest.TestCase):
    def test_testflight_is_scheduled_daily_and_dispatchable(self):
        text = WORKFLOW.read_text()
        self.assertEqual(schedule_problems(text), [])
        self.assertEqual(triggers(load(text))["schedule"], [{"cron": "0 9 * * *"}])

    def test_checker_rejects_a_workflow_without_its_schedule(self):
        text = WORKFLOW.read_text()
        stripped = re.sub(r"\n  schedule:\n(    .*\n)+", "\n", text)
        self.assertNotEqual(stripped, text, "the fixture edit must remove the schedule block")
        self.assertIn("no schedule trigger", schedule_problems(stripped))
        broken = text.replace("cron: '0 9 * * *'", "cron: 'nightly'")
        self.assertIn("invalid cron 'nightly'", schedule_problems(broken))
        undispatchable = re.sub(r"\n  workflow_dispatch:\n(    .*\n)+", "\n", text)
        self.assertNotEqual(undispatchable, text)
        self.assertTrue(any("workflow_dispatch" in p for p in schedule_problems(undispatchable)))


class UnitOnlyNightly(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.nightly = load(WORKFLOW.read_text())

    def test_the_nightly_runs_no_ui_tests_and_gates_on_the_unit_suite(self):
        self.assertEqual(nightly_problems(self.nightly), [])

    def test_each_assertion_goes_red(self):
        def mutated(change):
            nightly = copy.deepcopy(self.nightly)
            change(nightly["jobs"])
            return nightly_problems(nightly)

        def gate_call(jobs):
            jobs["regression"] = {"needs": "version", "uses": GATE_REF}

        def xcodebuild_test(jobs):
            jobs["unit-tests"]["steps"].append({"run": "xcodebuild test -workspace xcode/Msgr.xcworkspace"})

        def ui_selector(jobs):
            jobs["archive-check"]["steps"].append({"run": "python3 scripts/ci/ui-tests.py --mode full"})

        def simulator_destination(jobs):
            jobs["upload"]["steps"].append({"run": "xcodebuild -destination 'platform=iOS Simulator,name=X'"})

        def no_unit_job(jobs):
            jobs.pop("unit-tests")

        def unit_job_skips_tests(jobs):
            jobs["unit-tests"]["steps"] = [s for s in jobs["unit-tests"]["steps"] if s.get("run") != "make test"]

        def upload_ignores_units(jobs):
            jobs["upload"]["needs"] = ["version"]

        def upload_always(jobs):
            jobs["upload"]["if"] = "${{ always() && needs.version.outputs.mode == 'upload' }}"

        def upload_not_cancelled(jobs):
            jobs["upload"]["if"] = "${{ !cancelled() }}"

        def upload_failure_or_success(jobs):
            jobs["upload"]["if"] = "${{ failure() || success() }}"

        def make_ui_full(jobs):
            jobs["unit-tests"]["steps"].append({"run": "make ui-full"})

        def make_uitest_with_vars(jobs):
            jobs["archive-check"]["steps"].append({"run": "make -s UI_TEST_MODE=full uitest"})

        def make_gate(jobs):
            jobs["unit-tests"]["steps"].append({"run": "swift build && make gate"})

        def test_without_building(jobs):
            jobs["unit-tests"]["steps"].append({"run": "xcodebuild test-without-building -workspace x"})

        def no_release_checks(jobs):
            jobs.pop("release-checks")

        def release_checks_skip_plist(jobs):
            jobs["release-checks"]["steps"] = [
                s for s in jobs["release-checks"]["steps"] if "check_info_plist" not in s.get("run", "")]

        def release_checks_skip_lint(jobs):
            jobs["release-checks"]["steps"] = [
                s for s in jobs["release-checks"]["steps"] if "swiftlint" not in s.get("run", "")]

        def upload_ignores_release_checks(jobs):
            jobs["upload"]["needs"] = ["version", "unit-tests"]

        def no_release_config(jobs):
            jobs.pop("release-config")

        def release_config_skips_check_rb(jobs):
            jobs["release-config"]["steps"] = [
                s for s in jobs["release-config"]["steps"] if "check.rb" not in s.get("run", "")]

        def upload_ignores_release_config(jobs):
            jobs["upload"]["needs"] = ["version", "unit-tests", "release-checks"]

        for change in (gate_call, xcodebuild_test, ui_selector, simulator_destination, no_unit_job,
                       unit_job_skips_tests, upload_ignores_units, upload_always, upload_not_cancelled,
                       upload_failure_or_success, make_ui_full, make_uitest_with_vars, make_gate,
                       test_without_building, no_release_checks, release_checks_skip_plist,
                       release_checks_skip_lint, upload_ignores_release_checks,
                       no_release_config, release_config_skips_check_rb, upload_ignores_release_config):
            with self.subTest(change=change.__name__):
                self.assertNotEqual(mutated(change), [])

    def test_non_ui_make_targets_are_not_flagged(self):
        self.assertEqual(ui_make_targets("make test && make gate-checks && make archive-run"), [])
        self.assertEqual(ui_make_targets("make format-check; make -s ui-full"), ["ui-full"])


if __name__ == "__main__":
    unittest.main()
