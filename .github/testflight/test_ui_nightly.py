"""Pin the full UI nightly's locally observable configuration (MSGR-17.1-IOS).

The nightly (`ui-regression-nightly.yml`) must stay a scheduled, dispatchable entry that runs the WHOLE reusable gate
in full UI mode and uploads a producer receipt naming the commit it ran at. Whether GitHub has the workflow enabled
(`state: active`) is server state and is checked after publication (docs/manual-tests.md, MSGR-17.1-IOS — AC2);
everything a checkout can show is asserted here, and each assertion is proven able to go red on a mutated copy.
"""
import copy
import json
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NIGHTLY = ROOT / ".github/workflows/ui-regression-nightly.yml"
GATE = ROOT / ".github/workflows/claude-quality-gate.yml"
GATE_REF = "./.github/workflows/claude-quality-gate.yml"
CRON_FIELD = re.compile(r"^[0-9*,/-]+$")
FULL_MODE = "${{ github.event_name == 'pull_request' && 'focused' || 'full' }}"


def load(path):
    # Ruby/Psych is present on both CI runner types and on every Mac; avoid a Python YAML dependency.
    result = subprocess.run(["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.load_file(ARGV[0]))",
                             str(path)], check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


def triggers(workflow):
    # YAML 1.1 (Psych) reads the bare key `on` as the boolean true.
    value = workflow.get("on", workflow.get("true"))
    return value if isinstance(value, dict) else {}


def nightly_problems(nightly, gate):
    """Every reason the nightly would not run the full suite on schedule; empty when it would."""
    problems = []
    on = triggers(nightly)
    schedule = on.get("schedule")
    crons = [entry.get("cron", "") for entry in schedule] if isinstance(schedule, list) else []
    if not crons:
        problems.append("no schedule trigger")
    for cron in crons:
        fields = cron.split()
        if len(fields) != 5 or not all(CRON_FIELD.match(field) for field in fields):
            problems.append(f"invalid cron {cron!r}")
    if "workflow_dispatch" not in on:
        problems.append("no workflow_dispatch trigger (a canary cannot be dispatched)")
    jobs = nightly.get("jobs") or {}
    callers = [job for job in jobs.values() if job.get("uses") == GATE_REF]
    if len(callers) != 1:
        problems.append("the nightly does not call the reusable quality gate exactly once")
    for job in callers:
        if "if" in job:
            problems.append("the gate call is conditional")
        if job.get("secrets") != "inherit":
            problems.append("the gate call does not inherit secrets")
    if "workflow_call" not in triggers(gate):
        problems.append("the quality gate is not reusable (no workflow_call)")
    gate_jobs = gate.get("jobs") or {}
    simulator = gate_jobs.get("simulator") or {}
    if (simulator.get("env") or {}).get("UI_TEST_MODE") != FULL_MODE:
        problems.append("a non-PR run of the gate does not select the full UI suite")
    steps = simulator.get("steps") or []
    runs = " ".join(step.get("run", "") for step in steps)
    if "ui-tests.py --mode \"$UI_TEST_MODE\" --receipt build/ui-selection.json" not in runs:
        problems.append("the simulator leg does not write its producer receipt")
    receipts = [step for step in steps if str((step.get("with") or {}).get("name", "")).startswith(
        "ui-regression-receipt-")]
    if not receipts or any(step.get("if") != "always()" or step["with"].get("path") != "build/ui-selection.json"
                            for step in receipts):
        problems.append("the producer receipt is not uploaded on every outcome")
    required = (gate_jobs.get("build") or {}).get("needs") or []
    if sorted(required) != sorted(name for name in gate_jobs if name != "build"):
        problems.append("the aggregate job does not require every gate job")
    return problems


class UINightly(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.nightly = load(NIGHTLY)
        cls.gate = load(GATE)

    def test_nightly_is_scheduled_dispatchable_and_runs_the_full_gate(self):
        self.assertEqual(nightly_problems(self.nightly, self.gate), [])

    def test_the_receipt_names_the_commit_it_ran_at(self):
        source = (ROOT / "scripts/ci/ui-tests.py").read_text()
        self.assertIn("head=git(root, 'rev-parse', 'HEAD')", source)
        self.assertIn("workflowRun=os.environ.get('GITHUB_RUN_ID')", source)

    def test_each_assertion_goes_red(self):
        def mutated(change):
            nightly, gate = copy.deepcopy(self.nightly), copy.deepcopy(self.gate)
            change(nightly, gate)
            return nightly_problems(nightly, gate)

        def without_schedule(nightly, _):
            triggers(nightly).pop("schedule")

        def bad_cron(nightly, _):
            triggers(nightly)["schedule"] = [{"cron": "11 7 * *"}]

        def without_dispatch(nightly, _):
            triggers(nightly).pop("workflow_dispatch")

        def other_workflow(nightly, _):
            for job in nightly["jobs"].values():
                job["uses"] = "./.github/workflows/testflight.yml"

        def disabled_call(nightly, _):
            for job in nightly["jobs"].values():
                job["if"] = "false"

        def focused_everywhere(_, gate):
            gate["jobs"]["simulator"]["env"]["UI_TEST_MODE"] = "focused"

        def no_receipt_upload(_, gate):
            steps = gate["jobs"]["simulator"]["steps"]
            gate["jobs"]["simulator"]["steps"] = [
                s for s in steps if not str((s.get("with") or {}).get("name", "")).startswith("ui-regression-receipt-")]

        def aggregate_skips_simulator(_, gate):
            gate["jobs"]["build"]["needs"] = ["package", "release-config"]

        for change in (without_schedule, bad_cron, without_dispatch, other_workflow, disabled_call,
                       focused_everywhere, no_receipt_upload, aggregate_skips_simulator):
            with self.subTest(change=change.__name__):
                self.assertNotEqual(mutated(change), [])


if __name__ == "__main__":
    unittest.main()
