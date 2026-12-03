"""Pin the unit-only CI policy (owner, 2026-11-27): no workflow runs a UI / simulator suite, on any trigger.

GitHub-hosted CI is the merge authority and runs the unit work WHOLE; the lane's local gate is narrow and runs the UI
suite only when a change touches UI paths (.claude/gate-plan.json `suite: "ui"`). So no workflow step may run
`xcodebuild test`, `test-without-building`, `ui-tests.py`, a concrete simulator device destination or a UI-running
`make` target, and the quality gate's aggregate `build` job must require every other gate job. Compiling for the
generic simulator destination (`build-for-testing`, the gate's `app-build` job) is allowed: it boots nothing. This
replaces MSGR-17.1-IOS's scheduled full UI nightly (ui-regression-nightly.yml, removed). Each assertion is proven
able to go red on a mutated copy.
"""
import copy
import re
import unittest
from pathlib import Path

from test_schedule import load, triggers

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github/workflows"
GATE = "claude-quality-gate.yml"
UI_RUNS = (re.compile(r"\bxcodebuild\s+test(?![\w-])"), re.compile(r"test-without-building"),
           re.compile(r"ui-tests\.py"), re.compile(r"platform=iOS Simulator,"))
UI_MAKE_TARGETS = {"gate", "uitest", "uitest-run", "ui-full", "regressions", "uitest-regressions"}
MAKE_CALL = re.compile(r"\bmake\b([^;&|\n]*)")


def ui_problems(name, workflow):
    """Every step of `workflow` that would run a UI suite; empty when it runs none."""
    problems = []
    for job_name, job in (workflow.get("jobs") or {}).items():
        for step in job.get("steps") or []:
            text = str(step.get("run", ""))
            problems += [f"{name}/{job_name} runs {p.pattern!r}" for p in UI_RUNS if p.search(text)]
            for call in MAKE_CALL.finditer(text):
                problems += [f"{name}/{job_name} runs `make {t}`" for t in call.group(1).split() if t in UI_MAKE_TARGETS]
    return problems


def gate_problems(gate):
    """Every reason the quality gate would not be the unit-only merge authority."""
    problems = ui_problems(GATE, gate)
    jobs = gate.get("jobs") or {}
    if not {"push", "pull_request"} <= set(triggers(gate)):
        problems.append("the gate does not run on push and pull_request")
    required = (jobs.get("build") or {}).get("needs") or []
    if sorted(required) != sorted(name for name in jobs if name != "build"):
        problems.append("the aggregate job does not require every gate job")
    runs = " ".join(str(s.get("run", "")) for job in jobs.values() for s in job.get("steps") or [])
    # The lint, format and plist legs too: the TestFlight nightly no longer re-runs them, it trusts this gate (main-ci).
    for leg in ("swift build", "make test", "xcodebuild build-for-testing", "swiftlint lint --strict",
                "bash scripts/lint-selftest.sh", "make format-check", "make format-portability",
                "sh scripts/check_info_plist.sh App/Info.plist", "sh scripts/check_extension_plist.sh"):
        if leg not in runs:
            problems.append(f"the gate does not run {leg!r}")
    return problems


class UnitOnlyCI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflows = {p.name: load(p.read_text()) for p in sorted(WORKFLOWS.glob("*.yml"))}

    def test_no_workflow_runs_a_ui_suite(self):
        self.assertIn(GATE, self.workflows)
        self.assertNotIn("ui-regression-nightly.yml", self.workflows)
        for name, workflow in self.workflows.items():
            with self.subTest(workflow=name):
                self.assertEqual(ui_problems(name, workflow), [])

    def test_the_gate_runs_the_unit_work_and_requires_every_job(self):
        self.assertEqual(gate_problems(self.workflows[GATE]), [])

    def test_each_assertion_goes_red(self):
        def mutated(change):
            gate = copy.deepcopy(self.workflows[GATE])
            change(gate)
            return gate_problems(gate)

        def step(run):
            return lambda gate: gate["jobs"]["app-build"]["steps"].append({"run": run})

        def aggregate_skips_a_job(gate):
            gate["jobs"]["build"]["needs"] = ["package", "release-config"]

        def no_unit_suite(gate):
            for job in gate["jobs"].values():
                job["steps"] = [s for s in job.get("steps") or [] if s.get("run") != "make test"]

        def no_plist_check(gate):
            for job in gate["jobs"].values():
                job["steps"] = [s for s in job.get("steps") or [] if "check_info_plist" not in str(s.get("run", ""))]

        def no_strict_lint(gate):
            for job in gate["jobs"].values():
                job["steps"] = [s for s in job.get("steps") or [] if s.get("run") != "swiftlint lint --strict"]

        def no_pull_request(gate):
            triggers(gate).pop("pull_request")

        changes = {
            "xcodebuild test": step("xcodebuild test -workspace w -scheme Msgr"),
            "test-without-building": step("xcodebuild test-without-building -workspace w"),
            "ui-tests.py": step("python3 scripts/ci/ui-tests.py --mode full -- xcodebuild"),
            "device destination": step("xcodebuild build -destination 'platform=iOS Simulator,name=iPhone 17'"),
            "make uitest": step("make uitest DESTINATION=x"),
            "make ui-full": step("make ui-full"),
            "make gate": step("make gate"),
            "aggregate": aggregate_skips_a_job,
            "unit suite": no_unit_suite,
            "plist check": no_plist_check,
            "strict lint": no_strict_lint,
            "pull_request": no_pull_request,
        }
        for label, change in changes.items():
            with self.subTest(change=label):
                self.assertNotEqual(mutated(change), [])
        # Building for testing and preparing the UI build never count as a UI run.
        self.assertEqual(mutated(step("make uitest-prepare DERIVED_DATA=build/x")), [])


if __name__ == "__main__":
    unittest.main()
