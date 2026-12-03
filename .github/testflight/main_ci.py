"""Refuse a TestFlight upload unless the quality gate already passed on this exact commit.

The nightly used to re-run the gate's unit suite and its lint, format and plist legs on the self-hosted Mac. The gate
(claude-quality-gate.yml) already runs every one of them on each push to main, so the nightly now asks GitHub
whether that run succeeded for GITHUB_SHA instead of running them again.

Only `push` and `workflow_dispatch` gate runs whose head_sha is this commit count: both test exactly this sha. A
`pull_request` run's head_sha is the PR head, but it tests a merge ref, so it is ignored entirely (it neither passes
nor waits). The head_sha is re-checked here rather than trusted to the API's filter.

Per poll: any counted run that completed with success → pass (a later failed run on the same sha does not undo it:
same sha, same tree). Otherwise a counted run still queued or running → wait. Otherwise no counted run yet and under
NO_RUN_GRACE seconds since THIS job started (not since the commit; a merge seconds before the cron may not have
created its push run yet) → wait. Anything else → fail, printing every run found and how to recover. Transient API
errors are retried until DEADLINE; a 401 or 404 answer fails at once.
"""
import http.client
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from release_notes import github_api  # noqa: E402  (same directory; reuse its token-safe API helper)

GATE = "claude-quality-gate.yml"
COUNTED_EVENTS = frozenset({"push", "workflow_dispatch"})
PENDING = frozenset({"queued", "in_progress", "requested", "waiting", "pending"})
# github_api raises OSError("HTTP <code>"); these answers will not change by waiting (403 can be a rate limit: retried).
FATAL_HTTP = frozenset({"HTTP 401", "HTTP 404"})
NO_RUN_GRACE = 5 * 60
DEADLINE = 45 * 60
POLL = 60


def counted(runs, sha):
    return [run for run in runs if run.get("event") in COUNTED_EVENTS and run.get("head_sha") == sha]


def decide(runs, sha, elapsed):
    """'pass', 'wait' or 'fail' for the gate runs listed for `sha`, `elapsed` seconds into this job."""
    mine = counted(runs, sha)
    if any(run.get("status") == "completed" and run.get("conclusion") == "success" for run in mine):
        return "pass"
    if any(run.get("status") in PENDING for run in mine):
        return "wait"
    if not mine and elapsed < NO_RUN_GRACE:
        return "wait"
    return "fail"


def gate_runs(answer):
    """The answer's run list, refusing anything that is not a list of objects."""
    runs = answer.get("workflow_runs") if isinstance(answer, dict) else None
    if not isinstance(runs, list) or not all(isinstance(run, dict) for run in runs):
        raise ValueError("the GitHub API answered without a list of workflow runs")
    return runs


def describe(run):
    return (f"  run {run.get('id')} ({run.get('event')}, {run.get('head_sha')}): "
            f"{run.get('status')}/{run.get('conclusion')} {run.get('html_url', '')}")


def recovery(sha, ref, runs, reason):
    """How to get this commit uploaded, for the reason the check failed."""
    moved = (f"If {ref} has moved since, dispatch a NEW TestFlight run instead (gh workflow run testflight.yml "
             f"--ref {ref}): a re-run keeps this run's commit.")
    if reason == "api":
        return ["Check that this job's GITHUB_TOKEN has actions: read and that GitHub's API is up, then re-run this "
                "TestFlight run.", moved]
    if reason == "timeout":
        return [f"The gate run for {sha} is still running: let it finish, then re-run this TestFlight run.", moved]
    if counted(runs, sha):
        return [f"Re-run the failed gate run for {sha} (gh run rerun <id> --failed), then re-run this TestFlight run.",
                moved]
    return [f"No push or workflow_dispatch gate run exists for {sha}. If {ref} still points at it, dispatch the gate "
            f"(gh workflow run claude-quality-gate.yml --ref {ref}), then re-run this TestFlight run.", moved]


def check(repo, sha, api, ref="main", sleep=time.sleep, clock=time.monotonic, deadline=DEADLINE, poll=POLL):
    """Poll until the gate passed on `sha` (0) or the check fails or times out (1)."""
    start = clock()
    runs, error = [], None
    while True:
        elapsed = clock() - start
        try:
            runs = gate_runs(api(f"/repos/{repo}/actions/workflows/{GATE}/runs?head_sha={sha}&per_page=100"))
            error = None
            verdict = decide(runs, sha, elapsed)
        except (OSError, http.client.HTTPException, ValueError) as caught:
            error = caught
            verdict = "fail" if str(caught) in FATAL_HTTP else "wait"
        if verdict == "pass":
            print(f"The quality gate passed on {sha}:")
            print("\n".join(describe(run) for run in counted(runs, sha) if run.get("conclusion") == "success"))
            return 0
        if verdict == "fail" or elapsed >= deadline:
            reason = "api" if error else ("gate" if verdict == "fail" else "timeout")
            print(f"::error::Not uploading {sha}: " + {
                "api": f"the GitHub API did not answer ({error})",
                "gate": "the quality gate did not pass on this commit",
                "timeout": f"no gate run finished within {deadline}s"}[reason] + ".")
            if runs:
                print(f"Gate runs found for {sha}:")
                print("\n".join(describe(run) for run in runs))
            elif reason != "api":
                print(f"No gate runs found for {sha}.")
            print("\n".join(recovery(sha, ref, runs, reason)))
            return 1
        print(f"Waiting for the quality gate on {sha} ({int(elapsed)}s elapsed).", flush=True)
        sleep(poll)


def main(env=None, api=None, **kwargs):
    env = os.environ if env is None else env
    missing = [name for name in ("GITHUB_REPOSITORY", "GITHUB_SHA") if not env.get(name)]
    if api is None and not env.get("GITHUB_TOKEN"):
        missing.append("GITHUB_TOKEN")
    if missing:
        print(f"::error::main_ci.py needs {', '.join(missing)}")
        return 1
    api = api or github_api(env["GITHUB_TOKEN"])
    return check(env["GITHUB_REPOSITORY"], env["GITHUB_SHA"], api, ref=env.get("GITHUB_REF_NAME") or "main", **kwargs)


if __name__ == "__main__":
    sys.exit(main())
