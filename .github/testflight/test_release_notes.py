"""MSGR-26.1-IOS: pin the TestFlight What to Test notes producer and the distribute job that runs it.

A live run's notes (the distribute log's echo and the App Store Connect "What to Test" field) are remote state, read
after a nightly or dispatched run; docs/testflight-releases.md "Release notes" records where to look.
"""
import contextlib
import copy
import importlib.util
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/testflight.yml"
FIXTURE = json.loads((Path(__file__).parent / "fixtures/release-notes/runs.json").read_text())
SPEC = importlib.util.spec_from_file_location("release_notes", Path(__file__).with_name("release_notes.py"))
release_notes = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(release_notes)

SHA = {number: f"{number}" + "a" * 38 for number in (21, 22, 23, 24, 25)}
NO_CHANGES = "No changes since the previously uploaded build"
NOT_DERIVED = "Release notes could not be derived"


def jobs(run):
    return FIXTURE["jobs"][str(run["id"])]


def fixture_api(path):
    if "/actions/workflows/testflight.yml/runs" in path:
        return {"workflow_runs": FIXTURE["runs"] if path.endswith("&page=1") else []}
    run_id = path.split("/actions/runs/")[1].split("/")[0]
    return {"jobs": FIXTURE["jobs"][run_id]}


def fake_git(history, ancestors=None):
    """git over a fixed {(start, end): subjects} map; every key's start is an ancestor of its end."""
    ancestors = set(history) if ancestors is None else ancestors

    def git(args):
        if args[:2] == ["merge-base", "--is-ancestor"]:
            return (0 if (args[2], args[3]) in ancestors else 1), ""
        start, end = args[-1].split("..")
        return 0, "".join(f"{subject}\n" for subject in history[(start, end)])
    return git


def env(**overrides):
    values = {"RELEASE_MODE": "upload", "BUILD_NUMBER": "25.1", "APP_VERSION": "0.25.1",
              "GITHUB_RUN_NUMBER": "25", "GITHUB_REPOSITORY": "owner/msgr-ios"}
    values.update(overrides)
    return values


class Notes(unittest.TestCase):
    def test_one_bullet_per_change_oldest_first(self):
        text = release_notes.notes(["Fix A (#901)", "Add B (#902)"], SHA[22], "25.1", "0.25.1")
        lines = text.splitlines()
        self.assertEqual(lines[1:], ["- Fix A (#901)", "- Add B (#902)"])
        self.assertEqual([line for line in lines if line.startswith("- ")], lines[1:])
        self.assertIn("0.25.1 (25.1)", lines[0])
        self.assertIn(SHA[22][:12], lines[0])

    def test_a_change_without_a_subject_keeps_its_bullet(self):
        self.assertEqual(release_notes.bullets(["  ", "Fix A"]), ["- (no commit subject)", "- Fix A"])

    def test_an_empty_range_says_so(self):
        text = release_notes.notes([], SHA[22], "25.1", "0.25.1")
        self.assertIn(NO_CHANGES, text)
        self.assertIn("0.25.1 (25.1)", text)
        self.assertNotIn("- ", text)

    def test_an_over_limit_list_is_truncated_visibly(self):
        subjects = [f"Change {index} " + "x" * 80 for index in range(100)]
        text = release_notes.notes(subjects, SHA[22], "25.1", "0.25.1")
        self.assertLessEqual(len(text), release_notes.LIMIT)
        lines = text.splitlines()
        kept = [line for line in lines if line.startswith("- ")]
        self.assertTrue(kept)
        self.assertEqual(lines[-1], f"... list truncated ({100 - len(kept)} more changes)")
        self.assertEqual(kept, release_notes.bullets(subjects)[:len(kept)])

    def test_a_list_at_the_limit_is_not_truncated(self):
        header = release_notes.notes(["x"], SHA[22], "25.1", "0.25.1").splitlines()[0]
        subject = "y" * (release_notes.LIMIT - len(header) - 3)
        text = release_notes.notes([subject], SHA[22], "25.1", "0.25.1")
        self.assertEqual(len(text), release_notes.LIMIT)
        self.assertNotIn("truncated", text)

    def test_notes_are_never_blank(self):
        cases = {
            "changes": release_notes.notes(["Fix A"], SHA[22], "25.1", "0.25.1"),
            "empty range": release_notes.notes([], SHA[22], "25.1", "0.25.1"),
            "truncated": release_notes.notes(["z" * 5000], SHA[22], "25.1", "0.25.1"),
            "no marker": release_notes.derive(env(), lambda path: {"workflow_runs": [], "jobs": []}, fake_git({})),
            "api failure": release_notes.derive(env(), self.failing_api, fake_git({})),
        }
        for name, text in cases.items():
            with self.subTest(case=name):
                self.assertTrue(text.strip())
                self.assertLessEqual(len(text), release_notes.LIMIT)

    @staticmethod
    def failing_api(path):
        raise OSError("HTTP 403")


class Marker(unittest.TestCase):
    def test_the_last_actually_uploaded_run_is_the_marker(self):
        # 24 (red night) and 23 (distribute-only dispatch) uploaded nothing; 22 uploaded on its second attempt.
        self.assertEqual(release_notes.previous_upload(FIXTURE["runs"], jobs, 25), SHA[22])
        self.assertEqual(release_notes.previous_upload(FIXTURE["runs"], jobs, 22), SHA[21])
        self.assertIsNone(release_notes.previous_upload(FIXTURE["runs"], jobs, 21))

    def test_derive_lists_the_changes_since_the_marker(self):
        git = fake_git({(SHA[22], "HEAD"): ["Fix A (#901)", "Add B (#902)"]})
        text = release_notes.derive(env(), fixture_api, git)
        self.assertEqual(text.splitlines()[1:], ["- Fix A (#901)", "- Add B (#902)"])

    def test_derive_says_explicitly_when_nothing_changed(self):
        text = release_notes.derive(env(), fixture_api, fake_git({(SHA[22], "HEAD"): []}))
        self.assertIn(NO_CHANGES, text)

    def test_no_previous_upload_is_stated(self):
        runs_only_current = lambda path: ({"workflow_runs": FIXTURE["runs"][:1]} if "workflows" in path
                                          else {"jobs": FIXTURE["jobs"]["905"]})
        text = release_notes.derive(env(), runs_only_current, fake_git({}))
        self.assertIn(f"{NOT_DERIVED}: no previously uploaded build was found", text)

    def test_an_unreadable_api_is_stated_without_the_token(self):
        text = release_notes.derive(env(GITHUB_TOKEN="secret-token"), Notes.failing_api, fake_git({}))
        self.assertIn(f"{NOT_DERIVED}: the GitHub Actions history could not be read", text)
        self.assertNotIn("secret-token", text)

    def test_a_marker_outside_this_history_is_stated(self):
        git = fake_git({(SHA[22], "HEAD"): ["Fix A"]}, ancestors=set())
        text = release_notes.derive(env(), fixture_api, git)
        self.assertIn(f"{NOT_DERIVED}: the previously uploaded commit {SHA[22][:12]} is not in", text)

    def test_a_redistribution_lists_the_retried_builds_own_changes(self):
        git = fake_git({(SHA[21], SHA[22]): ["Fix A", "Add B"]})
        text = release_notes.derive(env(RELEASE_MODE="distribute", BUILD_NUMBER="22.2", APP_VERSION="0.22.2"),
                                    fixture_api, git)
        self.assertEqual(text.splitlines()[1:], ["- Fix A", "- Add B"])
        self.assertIn("0.22.2 (22.2)", text)

    def test_an_unmatched_redistribution_is_stated(self):
        for build in ("24.1", "14", "99.1"):
            with self.subTest(build=build):
                text = release_notes.derive(env(RELEASE_MODE="distribute", BUILD_NUMBER=build, APP_VERSION="0.1.0"),
                                            fixture_api, fake_git({}))
                self.assertIn(f"{NOT_DERIVED}: the redistributed build {build} could not be matched", text)

    def test_malformed_state_is_refused(self):
        for overrides in ({"RELEASE_MODE": ""}, {"BUILD_NUMBER": ""}, {"GITHUB_RUN_NUMBER": "0"}):
            with self.subTest(overrides=overrides), self.assertRaises(ValueError):
                release_notes.derive(env(**overrides), fixture_api, fake_git({}))


class Cli(unittest.TestCase):
    def run_main(self, values):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            release_notes.main(["derive"], values, fixture_api, fake_git({(SHA[22], "HEAD"): ["Fix A", "Add B"]}))
        return out.getvalue()

    def test_derive_sets_release_notes_and_echoes_them(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "github_env"
            path.write_text("EXISTING=1\n")
            log = self.run_main(env(GITHUB_ENV=str(path)))
            written = path.read_text()
        expected = release_notes.notes(["Fix A", "Add B"], SHA[22], "25.1", "0.25.1")
        self.assertTrue(written.startswith("EXISTING=1\nRELEASE_NOTES<<"))
        delimiter = written.splitlines()[1].split("<<")[1]
        self.assertEqual(written, f"EXISTING=1\nRELEASE_NOTES<<{delimiter}\n{expected}\n{delimiter}\n")
        self.assertNotIn(delimiter, expected)
        self.assertIn(expected, log)

    def test_derive_without_github_env_fails_loudly(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as raised:
            self.run_main(env())
        self.assertEqual(raised.exception.code, 1)
        self.assertIn("Release notes error: GITHUB_ENV is not set", err.getvalue())


def load(text):
    """Parse workflow YAML with Ruby/Psych, as test_schedule.py does (no Python YAML dependency)."""
    result = subprocess.run(["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.load($stdin.read))"],
                            input=text, check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


def wiring_problems(workflow):
    """Every reason the distribute job would not hand derived notes to `fastlane external` (empty = wired)."""
    job = (workflow.get("jobs") or {}).get("distribute") or {}
    problems = []
    if job.get("permissions") != {"contents": "read", "actions": "read"}:
        problems.append("distribute must have exactly contents: read and actions: read")
    if (workflow.get("permissions") or {}).get("contents") != "read":
        problems.append("the workflow's contents permission must stay read")
    steps = job.get("steps") or []

    def index(match):
        return next((number for number, step in enumerate(steps) if match(step)), None)
    checkout = index(lambda step: str(step.get("uses", "")).startswith("actions/checkout@"))
    derive = index(lambda step: "python3 .github/testflight/release_notes.py derive" in step.get("run", ""))
    fastlane = index(lambda step: "fastlane external" in step.get("run", ""))
    if checkout is None or (steps[checkout].get("with") or {}).get("fetch-depth") != 0:
        problems.append("distribute's checkout must fetch the full history (fetch-depth: 0)")
    if derive is None or fastlane is None or (checkout or 0) > derive or derive > fastlane:
        problems.append("the derive step must run after checkout and before fastlane external")
    else:
        derive_env = steps[derive].get("env") or {}
        if derive_env.get("GITHUB_TOKEN") != "${{ github.token }}":
            problems.append("the derive step needs the job token")
        if derive_env.get("RELEASE_MODE") != "${{ needs.version.outputs.mode }}":
            problems.append("the derive step needs the planned release mode")
    return problems


class Wiring(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = load(WORKFLOW.read_text())

    def test_distribute_derives_notes_before_submitting(self):
        self.assertEqual(wiring_problems(self.workflow), [])

    def test_each_assertion_goes_red(self):
        def steps(workflow):
            return workflow["jobs"]["distribute"]["steps"]

        def no_actions_read(workflow):
            workflow["jobs"]["distribute"]["permissions"].pop("actions")

        def contents_write(workflow):
            workflow["jobs"]["distribute"]["permissions"]["contents"] = "write"

        def shallow_checkout(workflow):
            steps(workflow)[0].pop("with")

        def no_derive(workflow):
            workflow["jobs"]["distribute"]["steps"] = [s for s in steps(workflow) if "release_notes" not in
                                                      s.get("run", "")]

        def derive_after_fastlane(workflow):
            step = next(s for s in steps(workflow) if "release_notes" in s.get("run", ""))
            steps(workflow).remove(step)
            steps(workflow).append(step)

        def no_token(workflow):
            next(s for s in steps(workflow) if "release_notes" in s.get("run", ""))["env"].pop("GITHUB_TOKEN")

        def no_mode(workflow):
            next(s for s in steps(workflow) if "release_notes" in s.get("run", ""))["env"].pop("RELEASE_MODE")

        for change in (no_actions_read, contents_write, shallow_checkout, no_derive, derive_after_fastlane,
                       no_token, no_mode):
            with self.subTest(change=change.__name__):
                workflow = copy.deepcopy(self.workflow)
                change(workflow)
                self.assertNotEqual(wiring_problems(workflow), [])


if __name__ == "__main__":
    unittest.main()
