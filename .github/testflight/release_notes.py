"""MSGR-26.1-IOS: derive a TestFlight build's "What to Test" notes from the commits since the last uploaded build.

The previously uploaded build is the most recent earlier run of testflight.yml whose `upload` job succeeded (in any
attempt). That is not simply the previous run number: a red night uploads nothing, and a distribute-mode dispatch
redistributes an existing build without uploading. The notes list one bullet per first-parent commit subject in
`<previous upload>..<this build>` (on `main` each one is a squash-merged PR title), oldest first. They are never
blank. An empty range gets an explicit "No changes" line. A range that cannot be derived (no previous upload, an
unreadable API, a commit missing from history) gets a "could not be derived: <reason>" line. A list over TestFlight's
4000-character limit is cut with a visible truncation line. `derive` writes the text to $GITHUB_ENV as RELEASE_NOTES
for `fastlane external` and echoes it to the job log.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
import uuid

LIMIT = 4000
WORKFLOW = "testflight.yml"
UPLOAD_JOB = "upload"
# Bounded history: 5 pages of 100 runs is months of nightlies; an older marker degrades to "could not be derived".
MAX_RUN_PAGES = 5
RUN_NUMBER = re.compile(r"[1-9][0-9]{0,3}")
# A build planned by version.py: <run number>.<run attempt>. Legacy integer builds name no run.
PLANNED_BUILD = re.compile(r"([1-9][0-9]{0,3})\.[1-9][0-9]?")


def uploaded(run, jobs_lookup):
    """True when some attempt of `run` completed its `upload` job successfully."""
    return any(job.get("name") == UPLOAD_JOB and job.get("conclusion") == "success" for job in jobs_lookup(run))


def previous_upload(runs, jobs_lookup, before_run_number):
    """The head_sha of the most recent run numbered below `before_run_number` that uploaded a build, else None."""
    earlier = [run for run in runs if int(run.get("run_number", 0)) < before_run_number]
    for run in sorted(earlier, key=lambda item: int(item["run_number"]), reverse=True):
        if uploaded(run, jobs_lookup):
            return run["head_sha"]
    return None


def bullets(subjects):
    """One "- <subject>" line per change, in the order given; a change without a subject still gets its bullet."""
    return [f"- {subject.strip() or '(no commit subject)'}" for subject in subjects]


def identity(build_number, app_version):
    return f"Build {app_version} ({build_number})"


def notes(subjects, previous, build_number, app_version, limit=LIMIT):
    """The notes for a derived range: bullets under a header, or an explicit no-changes line. Never blank."""
    marker = previous[:12]
    if not subjects:
        return f"{identity(build_number, app_version)}: No changes since the previously uploaded build ({marker})."
    header = f"{identity(build_number, app_version)}: changes since the previously uploaded build ({marker}):"
    lines = bullets(subjects)
    text = "\n".join([header, *lines])
    if len(text) <= limit:
        return text
    kept = [header]
    for index, line in enumerate(lines):
        rest = len(lines) - index - 1
        trailer = f"... list truncated ({rest} more changes)"
        if len("\n".join([*kept, line, trailer])) > limit:
            break
        kept.append(line)
    trailer = f"... list truncated ({len(lines) - (len(kept) - 1)} more changes)"
    return "\n".join([*kept, trailer])


def unavailable(reason, build_number, app_version):
    """The visible note for a build whose change list could not be derived. Never blank."""
    return f"{identity(build_number, app_version)}: Release notes could not be derived: {reason}."


def commit_subjects(git, previous, end):
    """First-parent subjects of previous..end, oldest first, or None when previous is not an ancestor of end."""
    if git(["merge-base", "--is-ancestor", previous, end])[0] != 0:
        return None
    code, output = git(["log", "--first-parent", "--reverse", "--format=%s", f"{previous}..{end}"])
    if code != 0:
        return None
    return output.splitlines()


def derive(env, api, git):
    """The notes for this run. `api(path)` returns parsed GitHub JSON; `git(args)` returns (exit code, stdout)."""
    mode = env.get("RELEASE_MODE", "")
    build_number = env.get("BUILD_NUMBER", "")
    app_version = env.get("APP_VERSION", "")
    run_number = env.get("GITHUB_RUN_NUMBER", "")
    if mode not in ("upload", "distribute"):
        raise ValueError("RELEASE_MODE must be upload or distribute")
    if not build_number or not app_version:
        raise ValueError("BUILD_NUMBER and APP_VERSION are required")
    if not RUN_NUMBER.fullmatch(run_number):
        raise ValueError("GITHUB_RUN_NUMBER must be 1..9999")
    try:
        runs = workflow_runs(env, api)
        jobs = jobs_lookup(env, api)
        end, before = "HEAD", int(run_number)
        if mode == "distribute":
            planned = PLANNED_BUILD.fullmatch(build_number)
            source = [run for run in runs if planned and int(run["run_number"]) == int(planned.group(1))]
            if not source or not uploaded(source[0], jobs):
                return unavailable(f"the redistributed build {build_number} could not be matched to the run that "
                                   "uploaded it", build_number, app_version)
            end, before = source[0]["head_sha"], int(planned.group(1))
        previous = previous_upload(runs, jobs, before)
    except (OSError, ValueError, KeyError, TypeError) as error:
        return unavailable(f"the GitHub Actions history could not be read ({type(error).__name__})",
                           build_number, app_version)
    if previous is None:
        return unavailable("no previously uploaded build was found", build_number, app_version)
    subjects = commit_subjects(git, previous, end)
    if subjects is None:
        return unavailable(f"the previously uploaded commit {previous[:12]} is not in this build's history",
                           build_number, app_version)
    return notes(subjects, previous, build_number, app_version)


def workflow_runs(env, api):
    repo = env["GITHUB_REPOSITORY"]
    runs = []
    for page in range(1, MAX_RUN_PAGES + 1):
        batch = api(f"/repos/{repo}/actions/workflows/{WORKFLOW}/runs?per_page=100&page={page}")["workflow_runs"]
        runs += batch
        if len(batch) < 100:
            break
    return runs


def jobs_lookup(env, api):
    repo = env["GITHUB_REPOSITORY"]
    return lambda run: api(f"/repos/{repo}/actions/runs/{int(run['id'])}/jobs?filter=all&per_page=100")["jobs"]


def github_api(token):
    def get(path):
        request = urllib.request.Request(f"https://api.github.com{path}", headers={
            "Accept": "application/vnd.github+json", "Authorization": f"Bearer {token}",
            "X-GitHub-Api-Version": "2022-11-28"})
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            # Never echo the request (it carries the token); the status is enough to diagnose.
            raise OSError(f"HTTP {error.code}") from None
    return get


def run_git(args):
    result = subprocess.run(["git", *args], capture_output=True, text=True, check=False)
    return result.returncode, result.stdout


def write_env(path, name, text):
    delimiter = f"EOF_{uuid.uuid4().hex}"
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(f"{name}<<{delimiter}\n{text}\n{delimiter}\n")


def main(argv=None, env=None, api=None, git=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("derive")
    parser.parse_args(argv)
    env = os.environ if env is None else env
    try:
        if not env.get("GITHUB_ENV"):
            raise ValueError("GITHUB_ENV is not set")
        if api is None:
            if not env.get("GITHUB_TOKEN"):
                raise ValueError("GITHUB_TOKEN is not set")
            api = github_api(env["GITHUB_TOKEN"])
        text = derive(env, api, git or run_git)
        write_env(env["GITHUB_ENV"], "RELEASE_NOTES", text)
    except (OSError, ValueError, KeyError) as error:
        parser.exit(1, f"Release notes error: {error}\n")
    print(f"TestFlight What to Test notes for this build:\n{text}")
    sys.stdout.flush()


if __name__ == "__main__":
    main()
