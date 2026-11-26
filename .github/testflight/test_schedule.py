"""MSGR-17.4-IOS / MSGR-17.9-IOS: pin the nightly TestFlight schedule and what the nightly runs.

The scheduled run of testflight.yml is the nightly on `main`. Since MSGR-17.9-IOS it runs NO UI tests: no job calls
the quality gate (whose simulator job runs XCUITest in full mode for any non-PR event), no step runs `xcodebuild
test`, `ui-tests.py`, a simulator destination or a UI-running `make` target, and no other workflow carries a
`schedule:` trigger. Its test gate is the unit suite (`unit-tests`: `swift build` + `make test`) and the quality gate's
non-UI security legs (`release-checks`) and its release-config leg (`release-config`: this directory's tests and
check.rb), all of which `upload` needs with no status function in its condition. The
full UI suite stays reachable on demand: a dispatched quality-gate run selects full mode. The quality-gate pins the
deleted test_ui_nightly.py held live on here too: the aggregate `build` job needs every other gate job, the simulator
leg writes its producer receipt and uploads it as `ui-regression-receipt-*` with `if: always()`, and ui-tests.py
records the commit (`head`) and the run (`workflowRun`) in it. `release-config` runs this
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
GATE = WORKFLOWS / "claude-quality-gate.yml"
# The dispatched (non-PR) gate run is where the full UI suite now lives.
FULL_MODE = "${{ github.event_name == 'pull_request' && 'focused' || 'full' }}"
# The simulator leg's producer receipt, its always-uploaded artifact, and what ui-tests.py records in it.
RECEIPT = "build/ui-selection.json"
RECEIPT_ARTIFACT = "ui-regression-receipt-"
UI_TESTS = ROOT / "scripts/ci/ui-tests.py"
RECEIPT_FIELDS = ("head=git(root, 'rev-parse', 'HEAD')", "workflowRun=os.environ.get('GITHUB_RUN_ID')")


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
    for name, workflow in sorted(others.items()):
        try:
            scheduled = "schedule" in triggers(workflow)
        except ValueError:
            scheduled = False
        if scheduled:
            problems.append(f"{name} is scheduled (testflight.yml must be the only scheduled workflow)")
    return problems


def gate_problems(gate):
    """Every reason the quality gate would not run the full UI suite on dispatch, would not write and upload its
    producer receipt, or would let its aggregate `build` job pass without every other gate job (empty = sound)."""
    problems = []
    if "workflow_dispatch" not in triggers(gate):
        problems.append("the quality gate cannot be dispatched (the on-demand full UI run)")
    gate_jobs = gate.get("jobs") or {}
    simulator = gate_jobs.get("simulator") or {}
    if (simulator.get("env") or {}).get("UI_TEST_MODE") != FULL_MODE:
        problems.append("a non-PR run of the gate does not select the full UI suite")
    steps = simulator.get("steps") or []
    runs = " ".join(step.get("run", "") for step in steps)
    if 'ui-tests.py --mode "$UI_TEST_MODE"' not in runs:
        problems.append("the simulator leg does not run the selected UI mode")
    if f'ui-tests.py --mode "$UI_TEST_MODE" --receipt {RECEIPT}' not in runs:
        problems.append("the simulator leg does not write its producer receipt")
    receipts = [s for s in steps if str((s.get("with") or {}).get("name", "")).startswith(RECEIPT_ARTIFACT)]
    if not receipts:
        problems.append(f"the simulator leg does not upload a {RECEIPT_ARTIFACT}* artifact")
    for step in receipts:
        if step.get("if") != "always()" or (step.get("with") or {}).get("path") != RECEIPT:
            problems.append(f"the receipt upload must run if: always() with path {RECEIPT}")
    need = (gate_jobs.get("build") or {}).get("needs") or []
    need = [need] if isinstance(need, str) else need
    if sorted(need) != sorted(name for name in gate_jobs if name != "build"):
        problems.append("the aggregate build job does not need every other gate job")
    return problems


def receipt_source_problems(source):
    """Every receipt field ui-tests.py would no longer record (empty = it names the commit and the run)."""
    return [f"ui-tests.py does not record {field}" for field in RECEIPT_FIELDS if field not in source]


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

        def upload_failure_or_success(jobs, _):
            jobs["upload"]["if"] = "${{ failure() || success() }}"

        def make_ui_full(jobs, _):
            jobs["unit-tests"]["steps"].append({"run": "make ui-full"})

        def make_uitest_with_vars(jobs, _):
            jobs["archive-check"]["steps"].append({"run": "make -s UI_TEST_MODE=full uitest"})

        def make_gate(jobs, _):
            jobs["unit-tests"]["steps"].append({"run": "swift build && make gate"})

        def test_without_building(jobs, _):
            jobs["unit-tests"]["steps"].append({"run": "xcodebuild test-without-building -workspace x"})

        def no_release_checks(jobs, _):
            jobs.pop("release-checks")

        def release_checks_skip_plist(jobs, _):
            jobs["release-checks"]["steps"] = [
                s for s in jobs["release-checks"]["steps"] if "check_info_plist" not in s.get("run", "")]

        def release_checks_skip_lint(jobs, _):
            jobs["release-checks"]["steps"] = [
                s for s in jobs["release-checks"]["steps"] if "swiftlint" not in s.get("run", "")]

        def upload_ignores_release_checks(jobs, _):
            jobs["upload"]["needs"] = ["version", "unit-tests"]

        def second_scheduled_workflow(_, others):
            others["ui-regression-nightly.yml"] = {"on": {"schedule": [{"cron": "11 7 * * *"}]}, "jobs": {}}

        def no_release_config(jobs, _):
            jobs.pop("release-config")

        def release_config_skips_check_rb(jobs, _):
            jobs["release-config"]["steps"] = [
                s for s in jobs["release-config"]["steps"] if "check.rb" not in s.get("run", "")]

        def upload_ignores_release_config(jobs, _):
            jobs["upload"]["needs"] = ["version", "unit-tests", "release-checks"]

        for change in (gate_call, xcodebuild_test, ui_selector, simulator_destination, no_unit_job,
                       unit_job_skips_tests, upload_ignores_units, upload_always, upload_not_cancelled,
                       upload_failure_or_success, make_ui_full, make_uitest_with_vars, make_gate,
                       test_without_building, no_release_checks, release_checks_skip_plist,
                       release_checks_skip_lint, upload_ignores_release_checks, second_scheduled_workflow,
                       no_release_config, release_config_skips_check_rb, upload_ignores_release_config):
            with self.subTest(change=change.__name__):
                self.assertNotEqual(mutated(change), [])

    def test_non_ui_make_targets_are_not_flagged(self):
        self.assertEqual(ui_make_targets("make test && make gate-checks && make archive-run"), [])
        self.assertEqual(ui_make_targets("make format-check; make -s ui-full"), ["ui-full"])


class OnDemandFullUISuite(unittest.TestCase):
    """The full UI suite left the nightly; a dispatched quality-gate run must still select it (was test_ui_nightly)."""

    @classmethod
    def setUpClass(cls):
        cls.gate = load(GATE.read_text())

    def test_a_dispatched_gate_run_selects_the_full_ui_suite(self):
        self.assertEqual(gate_problems(self.gate), [])

    def test_each_assertion_goes_red(self):
        def mutated(change):
            gate = copy.deepcopy(self.gate)
            change(gate)
            return gate_problems(gate)

        def undispatchable(gate):
            triggers(gate).pop("workflow_dispatch")

        def focused_everywhere(gate):
            gate["jobs"]["simulator"]["env"]["UI_TEST_MODE"] = "focused"

        def selector_ignores_mode(gate):
            for step in gate["jobs"]["simulator"]["steps"]:
                if "run" in step:
                    step["run"] = step["run"].replace('--mode "$UI_TEST_MODE"', "--mode focused")

        def selector_drops_receipt(gate):
            for step in gate["jobs"]["simulator"]["steps"]:
                if "run" in step:
                    step["run"] = step["run"].replace(f" --receipt {RECEIPT}", "")

        def receipt_steps(gate):
            return [s for s in gate["jobs"]["simulator"]["steps"]
                    if str((s.get("with") or {}).get("name", "")).startswith(RECEIPT_ARTIFACT)]

        def no_receipt_upload(gate):
            dropped = receipt_steps(gate)
            gate["jobs"]["simulator"]["steps"] = [s for s in gate["jobs"]["simulator"]["steps"] if s not in dropped]

        def receipt_not_always(gate):
            for step in receipt_steps(gate):
                step["if"] = "success()"

        def receipt_wrong_path(gate):
            for step in receipt_steps(gate):
                step["with"]["path"] = "build/other.json"

        def aggregate_skips_simulator(gate):
            gate["jobs"]["build"]["needs"] = ["package", "release-config"]

        def aggregate_skips_package(gate):
            gate["jobs"]["build"]["needs"] = ["simulator", "release-config"]

        for change in (undispatchable, focused_everywhere, selector_ignores_mode, selector_drops_receipt,
                       no_receipt_upload, receipt_not_always, receipt_wrong_path, aggregate_skips_simulator,
                       aggregate_skips_package):
            with self.subTest(change=change.__name__):
                self.assertNotEqual(mutated(change), [])

    def test_the_receipt_names_the_commit_it_ran_at(self):
        source = UI_TESTS.read_text()
        self.assertEqual(receipt_source_problems(source), [])
        for field in RECEIPT_FIELDS:
            with self.subTest(stripped=field):
                self.assertNotEqual(receipt_source_problems(source.replace(field, "")), [])


if __name__ == "__main__":
    unittest.main()
