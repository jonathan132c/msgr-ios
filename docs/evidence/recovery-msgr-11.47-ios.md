# MSGR-11.47-IOS recovery

The old branch lacked scripts/ci/ui-tests.py despite its gate-plan reference. Fast-forwarded to origin/main and reapplied all four staged WIP files. The wrapper now starts successfully. Re-run current gate and acceptance; preserve the WIP.

Original blocker:

no-progress: the last repair round changed NO code the gate can see — attempt 2 failed on a staged tree byte-identical to attempt 1's (sha256:c78927781940…). Another round has no reason to do better: a human should read the gate output (a repo-wide rule the ticket cannot satisfy in place — a file-length or complexity limit, a frozen API descriptor — is the usual cause) — the gate's own account of what failed: The iOS gate failed at the required `uitest` phase. Its command, `python3 scripts/ci/ui-tests.py`, could not run because `scripts/ci/ui-tests.py` does not exist in the ticket worktree (Errno 2, exit 2). The phase ran to completion and failed. The `framework-check` phase was not launched because a required phase had already failed. The first six phases passed: build, gate-checks, uitest-prepare, uitest-build, test and coverage-check. The `ui-tests.py` script is named in the committed `gate-plan.json`, so either the worktree is missing it or the plan references a script that isn't on this branch. The failure was journaled as `failed`.
