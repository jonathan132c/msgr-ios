"""Pin main_ci.py: the nightly uploads only a commit the quality gate already passed (push or dispatch runs only)."""
import contextlib
import http.client
import importlib.util
import io
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location("main_ci", Path(__file__).with_name("main_ci.py"))
main_ci = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(main_ci)

SHA = "b" * 40
OTHER_SHA = "c" * 40
REPO = "owner/msgr-ios"
PATH = f"/repos/{REPO}/actions/workflows/claude-quality-gate.yml/runs?head_sha={SHA}&per_page=100"


def run(event="push", status="completed", conclusion="success", number=1, sha=SHA):
    return {"id": number, "event": event, "status": status, "conclusion": conclusion, "head_sha": sha,
            "html_url": f"https://github.com/{REPO}/actions/runs/{number}"}


class Clock:
    """A fake monotonic clock that `sleep` advances."""
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds
        if self.now > 2 * main_ci.DEADLINE:
            raise AssertionError("main_ci.check never stopped polling")


def polled(*answers):
    """An API answering `answers` in order (repeating the last): a list is the run list, an Exception is raised, any
    other value is returned as the raw answer."""
    calls = []

    def api(path):
        calls.append(path)
        answer = answers[min(len(calls), len(answers)) - 1]
        if isinstance(answer, Exception):
            raise answer
        return {"workflow_runs": answer} if isinstance(answer, list) else answer
    return api, calls


def checked(api, **kwargs):
    clock = Clock()
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = main_ci.check(REPO, SHA, api, sleep=clock.sleep, clock=clock, **kwargs)
    return code, out.getvalue(), clock.now


class Decide(unittest.TestCase):
    def test_a_successful_push_or_dispatch_run_passes(self):
        self.assertEqual(main_ci.decide([run("push")], SHA, 0), "pass")
        self.assertEqual(main_ci.decide([run("workflow_dispatch")], SHA, 0), "pass")

    def test_pull_request_runs_are_ignored(self):
        # A PR run tests a merge ref, never exactly this sha: its success must not pass, its progress must not wait.
        self.assertEqual(main_ci.decide([run("pull_request")], SHA, main_ci.NO_RUN_GRACE), "fail")
        self.assertEqual(main_ci.decide([run("pull_request", "in_progress", None)], SHA, main_ci.NO_RUN_GRACE), "fail")

    def test_a_run_for_another_sha_never_counts(self):
        # Re-checked here, not trusted to the API's head_sha filter.
        self.assertEqual(main_ci.decide([run(sha=OTHER_SHA)], SHA, main_ci.NO_RUN_GRACE), "fail")
        self.assertEqual(main_ci.decide([run(status="queued", conclusion=None, sha=OTHER_SHA)], SHA,
                                        main_ci.NO_RUN_GRACE), "fail")

    def test_every_pending_status_waits(self):
        for status in ("queued", "in_progress", "requested", "waiting", "pending"):
            with self.subTest(status=status):
                self.assertEqual(main_ci.decide([run(status=status, conclusion=None)], SHA, 0), "wait")

    def test_a_finished_unsuccessful_run_fails(self):
        for conclusion in ("failure", "cancelled", "timed_out", "action_required", "skipped"):
            with self.subTest(conclusion=conclusion):
                self.assertEqual(main_ci.decide([run(conclusion=conclusion)], SHA, 0), "fail")

    def test_success_plus_a_newer_failure_still_passes(self):
        # Intentional: the same sha is the same tree, so one success proves it.
        self.assertEqual(main_ci.decide([run(conclusion="failure", number=2), run(number=1)], SHA, 0), "pass")

    def test_no_run_waits_out_the_grace_then_fails(self):
        self.assertEqual(main_ci.decide([], SHA, main_ci.NO_RUN_GRACE - 1), "wait")
        self.assertEqual(main_ci.decide([], SHA, main_ci.NO_RUN_GRACE), "fail")


class Check(unittest.TestCase):
    def test_asks_for_the_gate_runs_of_this_sha(self):
        api, calls = polled([run()])
        self.assertEqual(checked(api)[0], 0)
        self.assertEqual(calls, [PATH])

    def test_the_pass_lists_only_the_runs_that_justify_it(self):
        api, _ = polled([run(number=3), run("pull_request", number=4)])
        code, out, _ = checked(api)
        self.assertEqual(code, 0)
        self.assertIn("actions/runs/3", out)
        self.assertNotIn("actions/runs/4", out)

    def test_waits_for_a_running_gate_then_passes(self):
        api, calls = polled([run(status="in_progress", conclusion=None)], [run()])
        code, out, _ = checked(api)
        self.assertEqual(code, 0)
        self.assertEqual(len(calls), 2)
        self.assertIn("Waiting for the quality gate", out)

    def test_a_failed_gate_fails_at_once_with_runs_and_recovery(self):
        api, calls = polled([run(conclusion="failure", number=7)])
        code, out, _ = checked(api, ref="release")
        self.assertEqual((code, len(calls)), (1, 1))
        self.assertIn(f"::error::Not uploading {SHA}: the quality gate did not pass", out)
        self.assertIn(f"https://github.com/{REPO}/actions/runs/7", out)
        self.assertIn("gh run rerun <id> --failed", out)
        self.assertIn("gh workflow run testflight.yml --ref release", out)

    def test_pull_request_runs_alone_fail_after_the_grace(self):
        api, _ = polled([run("pull_request")])
        code, out, now = checked(api)
        self.assertEqual(code, 1)
        self.assertGreaterEqual(now, main_ci.NO_RUN_GRACE)
        self.assertIn("No push or workflow_dispatch gate run exists", out)

    def test_no_run_ever_fails_after_the_grace_with_the_dispatch_hint(self):
        api, _ = polled([])
        code, out, now = checked(api, ref="release")
        self.assertEqual(code, 1)
        self.assertGreaterEqual(now, main_ci.NO_RUN_GRACE)
        self.assertLess(now, main_ci.NO_RUN_GRACE + 2 * main_ci.POLL)
        self.assertIn("gh workflow run claude-quality-gate.yml --ref release", out)
        self.assertNotIn("gh run rerun", out)

    def test_a_gate_that_never_finishes_times_out_with_the_wait_hint(self):
        api, _ = polled([run(status="queued", conclusion=None)])
        code, out, now = checked(api)
        self.assertEqual(code, 1)
        self.assertGreaterEqual(now, main_ci.DEADLINE)
        self.assertIn("no gate run finished", out)
        self.assertIn("is still running", out)
        self.assertNotIn("gh run rerun", out)

    def test_transient_api_errors_are_retried(self):
        transient = (OSError("HTTP 502"), OSError("HTTP 403"), http.client.IncompleteRead(b""), {"workflow_runs": None})
        for error in transient:
            with self.subTest(error=repr(error)):
                api, calls = polled(error, [run()])
                self.assertEqual(checked(api)[0], 0)
                self.assertEqual(len(calls), 2)

    def test_api_errors_until_the_deadline_fail_with_the_api_hint(self):
        for error in (OSError("HTTP 502"), {"workflow_runs": None}, {"workflow_runs": ["not a run"]}):
            with self.subTest(error=repr(error)):
                api, _ = polled(error)
                code, out, now = checked(api)
                self.assertEqual(code, 1)
                self.assertGreaterEqual(now, main_ci.DEADLINE)
                self.assertIn("the GitHub API did not answer", out)
                self.assertIn("actions: read", out)
                self.assertNotIn("No push or workflow_dispatch gate run exists", out)
                self.assertNotIn("No gate runs found", out)

    def test_an_authorization_answer_fails_at_once(self):
        for status in ("HTTP 401", "HTTP 404"):
            with self.subTest(status=status):
                api, calls = polled(OSError(status))
                code, out, _ = checked(api)
                self.assertEqual((code, len(calls)), (1, 1))
                self.assertIn(status, out)


class Main(unittest.TestCase):
    ENV = {"GITHUB_REPOSITORY": REPO, "GITHUB_SHA": SHA, "GITHUB_REF_NAME": "release"}

    def main(self, api):
        clock = Clock()
        with contextlib.redirect_stdout(io.StringIO()) as out:
            code = main_ci.main(env=self.ENV, api=api, sleep=clock.sleep, clock=clock)
        return code, out.getvalue()

    def test_main_passes_on_this_commits_success(self):
        api, calls = polled([run()])
        self.assertEqual(self.main(api)[0], 0)
        self.assertEqual(calls, [PATH])

    def test_main_fails_on_this_commits_failure_and_names_its_ref(self):
        api, calls = polled([run(conclusion="failure")])
        code, out = self.main(api)
        self.assertEqual(code, 1)
        self.assertEqual(calls, [PATH])
        self.assertIn("--ref release", out)

    def test_main_refuses_without_its_environment(self):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(main_ci.main(env={}), 1)
        self.assertIn("GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_TOKEN", out.getvalue())


if __name__ == "__main__":
    unittest.main()
