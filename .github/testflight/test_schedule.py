"""MSGR-17.4-IOS / MSGR-17.9-IOS: pin the nightly TestFlight schedule and what the nightly runs.

The scheduled run of testflight.yml is the nightly on `main`. Since MSGR-17.9-IOS it runs NO UI tests: no job calls
the quality gate (whose simulator job runs XCUITest in full mode for any non-PR event), no step runs `xcodebuild
test`, `ui-tests.py` or a simulator destination, and no other workflow carries a `schedule:` trigger. Its test gate
is the unit suite (`unit-tests`: `swift build` + `make test`), which `upload` needs. `release-config` runs this
file, so losing the schedule, re-adding a UI leg or a second scheduled workflow fails CI. Whether GitHub has the
workflow ENABLED, and what a triggered run's job list and logs show, is remote state: docs/manual-tests.md
"MSGR-17.9-IOS" records that observation.
"""
import copy
import json
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github/workflows"
WORKFLOW = WORKFLOWS / "testflight.yml"
GATE_REF = "./.github/workflows/claude-quality-gate.yml"
# Five cron fields, each a number, `*`, a list, a range or a step.
CRON = re.compile(r"^\s*(\S+\s+){4}\S+\s*$")
# Any of these in a nightly step means a UI (XCUITest) run on a simulator destination.
UI_MARKERS = ("xcodebuild test", "ui-tests.py", "platform=iOS Simulator")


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


def nightly_problems(nightly, others):
    """Every reason the nightly would run a UI test or would not gate on the unit suite (empty = unit-only).

    `nightly` is testflight.yml parsed; `others` maps every OTHER workflow file name to its parsed form.
    """
    problems = []
    jobs = nightly.get("jobs") or {}
    for name, job in jobs.items():
        if job.get("uses") == GATE_REF:
            problems.append(f"job {name!r} calls the quality gate (its simulator job runs XCUITest)")
        for step in job.get("steps") or []:
            text = f"{step.get('run', '')} {step.get('uses', '')}"
            problems += [f"job {name!r} runs {marker!r}" for marker in UI_MARKERS if marker in text]
    unit = jobs.get("unit-tests") or {}
    runs = [step.get("run", "") for step in unit.get("steps") or []]
    if "swift build" not in runs or "make test" not in runs:
        problems.append("no unit-tests job running `swift build` and `make test`")
    upload = jobs.get("upload") or {}
    needs = upload.get("needs") or []
    if "unit-tests" not in ([needs] if isinstance(needs, str) else needs):
        problems.append("upload does not need unit-tests")
    condition = str(upload.get("if", ""))
    if "always()" in condition or "cancelled()" in condition:
        problems.append("upload runs even when unit-tests failed")
    for name, workflow in sorted(others.items()):
        try:
            scheduled = "schedule" in triggers(workflow)
        except ValueError:
            scheduled = False
        if scheduled:
            problems.append(f"{name} is scheduled (testflight.yml must be the only scheduled workflow)")
    return problems


def other_workflows():
    return {path.name: load(path.read_text()) for path in sorted(WORKFLOWS.glob("*.y*ml")) if path != WORKFLOW}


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
        cls.others = other_workflows()

    def test_the_nightly_runs_no_ui_tests_and_gates_on_the_unit_suite(self):
        self.assertEqual(nightly_problems(self.nightly, self.others), [])

    def test_each_assertion_goes_red(self):
        def mutated(change):
            nightly, others = copy.deepcopy(self.nightly), copy.deepcopy(self.others)
            change(nightly["jobs"], others)
            return nightly_problems(nightly, others)

        def gate_call(jobs, _):
            jobs["regression"] = {"needs": "version", "uses": GATE_REF}

        def xcodebuild_test(jobs, _):
            jobs["unit-tests"]["steps"].append({"run": "xcodebuild test -workspace xcode/Msgr.xcworkspace"})

        def ui_selector(jobs, _):
            jobs["archive-check"]["steps"].append({"run": "python3 scripts/ci/ui-tests.py --mode full"})

        def simulator_destination(jobs, _):
            jobs["upload"]["steps"].append({"run": "xcodebuild -destination 'platform=iOS Simulator,name=X'"})

        def no_unit_job(jobs, _):
            jobs.pop("unit-tests")

        def unit_job_skips_tests(jobs, _):
            jobs["unit-tests"]["steps"] = [s for s in jobs["unit-tests"]["steps"] if s.get("run") != "make test"]

        def upload_ignores_units(jobs, _):
            jobs["upload"]["needs"] = ["version"]

        def upload_always(jobs, _):
            jobs["upload"]["if"] = "${{ always() && needs.version.outputs.mode == 'upload' }}"

        def upload_not_cancelled(jobs, _):
            jobs["upload"]["if"] = "${{ !cancelled() }}"

        def second_scheduled_workflow(_, others):
            others["ui-regression-nightly.yml"] = {"on": {"schedule": [{"cron": "11 7 * * *"}]}, "jobs": {}}

        for change in (gate_call, xcodebuild_test, ui_selector, simulator_destination, no_unit_job,
                       unit_job_skips_tests, upload_ignores_units, upload_always, upload_not_cancelled,
                       second_scheduled_workflow):
            with self.subTest(change=change.__name__):
                self.assertNotEqual(mutated(change), [])


if __name__ == "__main__":
    unittest.main()
