# UI regression cadence

The normal gate uses mandatory smoke/native contracts and tests covering changed
features. The comparison base is the merge-base against origin/main (or the PR
base SHA), including local changes. Policy rules are ordered: specific files first,
then broader module fallbacks. Shared, unmapped, renamed/deleted changes and missing
history run the full suite. Explicit ticket acceptance proofs remain required.

Scheduled/manual regression workflows and release prerequisites run the complete
unfiltered suite. Each attempt retains its own producer receipt and native test
artifacts. Nightly concurrency is independent of PR cancellation. A receipt records
mode, selection reason, exact command, merge base, commit, dirty tree and exit code;
CI also records its workflow run and attempt. Incomplete receipts never prove a pass.

The generated runner and policy come from gantry tools/ui-regression. Update those
canonical sources and run rollout.py rather than hand-editing the generated copies.
