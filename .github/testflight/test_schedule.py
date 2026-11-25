"""MSGR-17.4-IOS: pin the nightly TestFlight schedule on the default branch.

The scheduled run of testflight.yml is the only place the FULL UI suite runs against `main` (pull requests run the
focused selection), so a workflow that silently lost its `schedule:` trigger would stop catching full-only
regressions without any job going red. `release-config` runs this file, so removing the trigger fails CI.
Whether GitHub has the workflow ENABLED is remote state (`gh api .../actions/workflows/testflight.yml --jq .state`);
docs/manual-tests.md "MSGR-17.4-IOS — AC2" records that observation.
"""
import json
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/testflight.yml"
# Five cron fields, each a number, `*`, a list, a range or a step.
CRON = re.compile(r"^\s*(\S+\s+){4}\S+\s*$")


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


class NightlySchedule(unittest.TestCase):
    def test_testflight_is_scheduled_daily_and_dispatchable(self):
        text = WORKFLOW.read_text()
        self.assertEqual(schedule_problems(text), [])
        self.assertEqual(triggers(load(text))["schedule"], [{"cron": "0 9 * * *"}])

    def test_the_scheduled_run_reaches_the_full_regression_gate(self):
        jobs = load(WORKFLOW.read_text())["jobs"]
        self.assertEqual(jobs["regression"]["uses"], "./.github/workflows/claude-quality-gate.yml")
        gate = load((ROOT / ".github/workflows/claude-quality-gate.yml").read_text())
        self.assertIn("workflow_call", triggers(gate))
        # A non-PR event (schedule, dispatch) runs the full suite, never the focused selection.
        mode = gate["jobs"]["simulator"]["env"]["UI_TEST_MODE"]
        self.assertEqual(mode, "${{ github.event_name == 'pull_request' && 'focused' || 'full' }}")

    def test_only_a_manual_run_can_skip_the_regression_gate(self):
        jobs = load(WORKFLOW.read_text())["jobs"]
        self.assertIn("!inputs.skip_regression", jobs["regression"]["if"])
        self.assertIn("needs.regression.result == 'success' || (inputs.skip_regression", jobs["upload"]["if"])
        dispatch = triggers(load(WORKFLOW.read_text()))["workflow_dispatch"]["inputs"]["skip_regression"]
        self.assertEqual((dispatch["type"], dispatch["default"]), ("boolean", False))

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


if __name__ == "__main__":
    unittest.main()
