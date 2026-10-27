# AC3: producer-recorded formatting regression

The same assertion scans `Sources/MsgrAppShell/MsgrAppDelegate.swift` using the repair's
`scripts/ci/format-portability.py`. On the real failed nightly commit
`2eb6c811984c69d3c32964ccf5c1fb78fad08bd9`, it exits 1 at line 47; on the repair it exits 0.
The working directory is explicit on both runs. A missing or different working directory
is not evidence that this source was scanned.

Local producer receipts and stdout are retained under `.build/ac3-proof/`:

- `red.json`: complete execution, exit 1, workspace is the detached pre-fix checkout.
- `green.json`: complete execution, exit 0, workspace is this repair checkout.
- `red.log` and `green.log`: actual producer output.

Both runs use the gantry `test_lifecycle.py run` entry point with `--admission`,
`--mode read`, `--workspace` and `--cwd` set to the corresponding checkout, and the same
command: `python3 <repair-worktree>/scripts/ci/format-portability.py Sources/MsgrAppShell/MsgrAppDelegate.swift`.
The receipts record their input fingerprints, runtime, command, working directory and run identity.
The earlier prose transcript remains historical context; these receipts are the executed local proof.
They do not assert that a nightly ran at the unpublished repair commit. That obligation stays pending
in `docs/manual-tests.md` until publication and the build-matching live run.
