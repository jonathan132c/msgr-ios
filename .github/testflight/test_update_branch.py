"""Pin the quality gate's `update-branch` job: a behind pull request is brought up to date before the suite runs.

Strict branch protection re-runs CI after every update-branch, so a suite run on a behind head is spent twice. The
gate's first job merges the base into a behind pull request branch, approves the pull_request run GitHub parks for
that push (a workflow_dispatch run's checks never reach the PR's status rollup) and cancels itself; every refusal leaves the branch alone and the suite runs as before. This pins the parts whose loss
would be silent: it is the first job, every gate job waits for it with no condition (nothing is ever skipped), it
holds exactly the three write scopes it needs and never checks out pull request code, it acts only on a
same-repository pull_request run's first attempt, passes values through env rather than `${{ }}` in the script,
and binds the update to the head it inspected. Each assertion is proven able to go red on a mutated copy.
"""
import copy
import unittest
from pathlib import Path

from test_schedule import load

ROOT = Path(__file__).resolve().parents[2]
GATE = ROOT / ".github/workflows/claude-quality-gate.yml"
TEST_JOBS = ("release-config", "package", "app-build")
SCOPES = {"contents": "write", "pull-requests": "write", "actions": "write"}
GUARDS = ('[ "$EVENT" = pull_request ] || keep', '[ "$HEAD_REPO" = "$GH_REPO" ] || keep',
          '[ "$ATTEMPT" = 1 ] || keep', 'expected_head_sha="$HEAD_SHA"')


def update_branch_problems(gate):
    """Every reason the gate would not update a behind pull request safely; empty when it would."""
    jobs = gate.get("jobs") or {}
    job = jobs.get("update-branch")
    if not isinstance(job, dict):
        return ["the gate has no update-branch job"]
    problems = []
    if list(jobs)[0] != "update-branch":
        problems.append("update-branch is not the first job")
    if job.get("permissions") != SCOPES:
        problems.append(f"update-branch permissions are {job.get('permissions')!r}, not {SCOPES!r}")
    if "if" in job:
        problems.append("update-branch is conditional")
    steps = job.get("steps") or []
    if any("actions/checkout" in str(step.get("uses", "")) for step in steps):
        problems.append("update-branch checks out pull request code")
    script = "\n".join(str(step.get("run", "")) for step in steps)
    problems += [f"update-branch lacks {guard!r}" for guard in GUARDS if guard not in script]
    if "${{" in script:
        problems.append("update-branch interpolates an expression into its script")
    if "actions/runs/$id/approve" not in script:
        problems.append("update-branch does not approve the parked pull_request run")
    # A workflow_dispatch run's checks never reach the pull request's status rollup, so the lane would see no CI.
    if "gh workflow run" in script:
        problems.append("update-branch dispatches a run the pull request cannot see")
    for name in TEST_JOBS:
        test_job = jobs.get(name) or {}
        if test_job.get("needs") != ["update-branch"]:
            problems.append(f"{name} does not wait for update-branch")
        if "if" in test_job:
            problems.append(f"{name} is conditional")
    return problems


class UpdateBranchJob(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.gate = load(GATE.read_text())

    def test_committed_gate_updates_a_behind_pull_request_safely(self):
        self.assertEqual(update_branch_problems(self.gate), [])

    def mutated(self, change):
        gate = copy.deepcopy(self.gate)
        change(gate["jobs"])
        return update_branch_problems(gate)

    def test_missing_job_is_red(self):
        self.assertTrue(self.mutated(lambda jobs: jobs.pop("update-branch")))

    def test_a_test_job_that_skips_the_wait_is_red(self):
        self.assertTrue(self.mutated(lambda jobs: jobs["package"].pop("needs")))

    def test_a_conditional_test_job_is_red(self):
        self.assertTrue(self.mutated(lambda jobs: jobs["app-build"].update({"if": "false"})))

    def test_a_checkout_in_update_branch_is_red(self):
        self.assertTrue(self.mutated(
            lambda jobs: jobs["update-branch"]["steps"].insert(0, {"uses": "actions/checkout@v4"})))

    def test_wider_permissions_are_red(self):
        self.assertTrue(self.mutated(lambda jobs: jobs["update-branch"]["permissions"].update({"packages": "write"})))

    def test_a_dropped_event_guard_is_red(self):
        def drop(jobs):
            step = jobs["update-branch"]["steps"][0]
            step["run"] = step["run"].replace('[ "$EVENT" = pull_request ] || keep', "true")
        self.assertTrue(self.mutated(drop))

    def test_an_inline_expression_in_the_script_is_red(self):
        def inline(jobs):
            step = jobs["update-branch"]["steps"][0]
            step["run"] += '\necho "${{ github.head_ref }}"'
        self.assertTrue(self.mutated(inline))


    def test_update_branch_not_first_is_red(self):
        def reorder(jobs):
            job = jobs.pop("update-branch")
            jobs["update-branch"] = job
        self.assertIn("update-branch is not the first job", self.mutated(reorder))

    def test_a_conditional_update_branch_is_red(self):
        self.assertIn("update-branch is conditional", self.mutated(lambda jobs: jobs["update-branch"].update({"if": "false"})))

    def test_each_dropped_guard_is_red(self):
        for guard in GUARDS:
            def drop(jobs, guard=guard):
                step = jobs["update-branch"]["steps"][0]
                step["run"] = step["run"].replace(guard, "true")
            with self.subTest(guard=guard):
                self.assertIn(f"update-branch lacks {guard!r}", self.mutated(drop))

    def test_dispatching_instead_of_approving_is_red(self):
        def dispatch(jobs):
            step = jobs["update-branch"]["steps"][0]
            step["run"] = step["run"].replace('gh api -X POST "repos/$GH_REPO/actions/runs/$id/approve"',
                                              'gh workflow run "$WORKFLOW_FILE" --ref "$HEAD_REF"')
        problems = self.mutated(dispatch)
        self.assertIn("update-branch does not approve the parked pull_request run", problems)
        self.assertIn("update-branch dispatches a run the pull request cannot see", problems)


if __name__ == "__main__":
    unittest.main()
