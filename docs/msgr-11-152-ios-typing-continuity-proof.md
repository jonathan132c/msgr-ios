# MSGR-11.152-IOS typing continuity

`ConversationListNotices` keeps one `TypingIndicatorView` while either live typing or its receive fade exists.
Its retained animation origin drives shimmer and dots throughout the transition. `TypingFade.start` separately
drives the existing 140 ms ease-in opacity 1 → 0 and upward offset 0 → −6 pt. The same hierarchy becomes hidden
from accessibility when fading starts. Reduced motion keeps plain text and static 80% dots, with an active
opacity-only fade timeline. Expiry and explicit stop still remove the row immediately.

The frame observer is internal DEBUG observation. Its clock override defaults to nil and is absent in Release;
normal rendering uses `Date()` and `TimelineView.Context.date`. Frame values directly feed the rendered gradient,
three dot poses, opacity and offset. A local preference measures the actual row before its visual offset. Its
consumer lives beside the row inside `TimelineView`, with an environment callback relaying completed measurements
to the host, so delivery does not depend on preferences escaping the timeline's content graph. Mounted observer
IDs preserve the exactly-one-row check and ensure an old row's teardown cannot clear a new row's measurements.
No test passes an animation origin into a replacement indicator.

## Evidence status

**AC3 requires a controller-owned proof on the final tree and its terminal receipt.**
This document describes the validation procedure; it is not an execution receipt. Artifacts left in `.build`
must match the final source hashes and accompany the controller's receipt in the acceptance brief. A focused
gate selecting other typing suites cannot establish that this regression executed, or that it failed on the
baseline. The implementation phase leaves setup, builds, tests, lint, formatting and lifecycle execution to the
controller.

The `--prove` command below closes the execution path: one controller-owned command must run all nine continuity
tests green on this tree, then the named regression red on the instrumented baseline, before reporting success.
It preserves each test process's arguments, cwd, terminal status, stdout/stderr log, xUnit results and frame trace.
These local process records supplement the controller's authoritative receipt; they are not engine receipts.
Neither preparation nor a red-only run establishes the combined proof.

## Controller-owned checks

These commands are reproducible instructions, **not executed evidence**. The implementation step was explicitly
instructed not to run setup, builds, tests, lint or lifecycle commands. The controller owns those checks and their
terminal receipts. Run its lifecycle wrapper from the kit root, passing this worktree as both `--workspace` and
`--cwd`, and use the prepared absolute Swift executable below for SwiftPM commands. Do not change runtime-owned
cache, SDK, credential, package-root or dependency-resolution options.

Required host: Apple-silicon macOS 14+, Swift 6, AppKit/WindowServer with functioning SwiftUI layout delivery. The
host's Reduce Motion setting does not matter: the suite pins it through the DEBUG-only
`TypingIndicatorMotion.testSystemReducesMotion` seam. No simulator or server is needed for these regressions.
Missing frame delivery, timeouts and Reduce Motion mismatches fail; they do not skip or use blank-render fallbacks.

Use the controller-prepared executable for the current worktree and session:

```text
<worktree>/.build/gantry-native-runtime/<session>/bin/swift
```

Pass these argument lists to that executable through the controller's lifecycle wrapper:

```text
build --target MsgrConversationFeatureTests
test --parallel --num-workers 1 --disable-swift-testing --filter TypingIndicatorContinuityTests --xunit-output .build/msgr-11-152/green.xml
```

Also run `swiftlint lint --strict` and `make format-check` through the wrapper. Run the new verifier tests with
`python3 -m unittest discover -s scripts/ci -p test_typing_indicator_continuity_proof.py`. They use synthetic
Swift-process outputs to pin rejection of incomplete evidence; they do not prove the Swift behavior themselves.
Execute only this ticket's test files during implementation verification; the workflow owns its focused gate
and post-PR CI owns the full suite.
The xUnit parent directory must exist before running tests (the proof preparation below creates it).

The nine tests cover continuity after 420 ms and advancement at 490/559 ms, the unchanged fade curve and delayed
received bubble, reduced motion, expiry, explicit stop and timer cancellation, typing refresh, fade cleanup and a
fresh next session, renewed typing cancelling a fade, and measured row height plus its 10 pt structural gap.
They use a real encrypted temporary database and `MessageStore.apply(.typing)` → model observation → production
notices → indicator, then `MessageStore.apply(.text)` to clear typing in the received message's transaction.
Every asynchronous assertion waits on model/frame/layout or sleeper signals with a five-second bound.
The fixture initializes AppKit, orders its window front regardless of application activation, and explicitly
lays out and displays after observed model changes. Setup first awaits the outer notices layout, separating a
host-delivery failure from a missing indicator frame. Removal waits for model cleanup before driving its display.

Executed tests write `.build/msgr-11-152/{continuity-frame-trace,fade-pose-trace,reduced-motion-frame-trace,
expiry-lifecycle-trace,stop-lifecycle-trace,measured-layout-trace}.json`. The continuity trace includes last live and
first fade frames at the same injected date, their real retained origins and all phase values supplied to rendering.
Layout evidence measures the notices hierarchy including two 1 pt host markers; its empty height is 2 pt, and its
occupied height is `2 + caption-row-height + messageSpacing`. Presence alone is not the height assertion.
Frame waits require the outer layout measurement to match the indicator's timestamp and fade start, with a positive
indicator size and an occupied typing slot. Presence is part of the measurement because empty and live layouts can
share a timestamp and a nil fade start. Removal waits for a current empty-slot measurement as well as row teardown.
The layout trace records actual heights at live, first fade, midpoint and removal. Both fade-end
samples advance 1 ms beyond the endpoint to avoid a residual opacity caused by fractional-second `Date` rounding.
The midpoint's six-point offset assertion scales the opacity tolerance by six for the same rounding uncertainty.
The reduced-motion trace also samples the live row at 420 ms before receipt, asserting its timeline remains paused,
its text has no shimmer, and all three dots retain their resting pose before the opacity fade begins.

## Assertion-level pre-fix proof

The approved baseline is `6feefb324eea59700dc6d93c06eb1095374efebe`. The controller first runs, through its wrapper:

```text
python3 scripts/typing-indicator-continuity-proof.py --prepare --baseline 6feefb324eea59700dc6d93c06eb1095374efebe
```

This creates an archived baseline copy at `.build/msgr-11-152/pre-fix-tree` inside the worktree. It preserves the
separate live/fade branches and the fresh indicator in `TypingFadeOutView`. Instrumentation adds the same controlled
clock and the same local frame/geometry observer; the original text and dots still render from their original
elapsed-time expression. A DEBUG environment marker identifies the fading frame. The outer fade reads the injected
clock too. No origin is passed across branches. `instrumentation.diff` records these edits, and
`baseline-manifest.json` records source/input hashes. The script refuses to overwrite an existing copy.

A prepared adapter is bound to its package root. **The main worktree's adapter cannot run the baseline copy.** The
controller must prepare a separate adapter bound to the baseline tree, using its normal dependency setup. The proof
never falls back to the system Swift shim or overrides package/cache flags.
With both adapters prepared, the controller records the combined proof using `verify_feature.py run` from the kit
root, after the workflow has established its prove stamp for the final tree. This is an instruction for the
controller, not a command executed by the implementation phase:

```text
python3 .claude/skills/run-ticket-lane/engine/verify_feature.py run subprojects/boards/MSGR/impl MSGR-11.152-IOS --ac 3 --name prove-typing-continuity --cwd /Users/jonathan/Github/ocm_mobileapps_ecom_forge/subprojects/repos/.worktrees/ios-msgr-11-152-ios --timeout 1900 --resource build -- python3 scripts/typing-indicator-continuity-proof.py --prove --baseline 6feefb324eea59700dc6d93c06eb1095374efebe --swift <worktree-adapter> --baseline-swift <baseline-adapter>
```

Await that exact controller session until its receipt is terminal. Include the receipt in the next acceptance
brief. A missing or incomplete receipt leaves AC3 unproven even if artifacts exist. No source may change between
the proof and acceptance; otherwise the controller must run it again.

`--prove` selects exactly `TypingIndicatorContinuityTests` on this tree and exactly
`TypingIndicatorContinuityTests.testReceivePreservesOriginAndAdvancesPhases` on the baseline. It removes each
execution's prior XML and continuity trace first. It requires all nine named current tests, no failures/skips/errors,
the retained origin, equal first-fade/last-live phases, and continued shimmer/dot advancement in five measured frames.
The baseline must fail the three named origin/shimmer/dot assertions and record the fresh origin and reset phases.
Only then does `proof.json` contain `verified: true` with `scope: green-and-pre-fix-red`, hashes of the current inputs
and evidence artifacts, and the validated results for both runs. It prints both selections and exit statuses into
the controller's captured output. A failed rerun replaces a prior verified result with `verified: false`.

Preserve `.build/msgr-11-152/{proof.json,green.xml,green-frame-trace.json,green.log,green-run.json,pre-fix.xml,
pre-fix-frame-trace.json,pre-fix.log,pre-fix-run.json,instrumentation.diff,baseline-manifest.json}` alongside the
terminal engine receipt. `*-run.json` records the child process's actual status; a timeout leaves `complete: false`.
The two XML documents and traces remain distinct, so neither run overwrites the other's evidence.

For diagnosis, the controller can run only the red half:

```text
python3 scripts/typing-indicator-continuity-proof.py --pre-fix-red --baseline 6feefb324eea59700dc6d93c06eb1095374efebe --swift <baseline-tree>/.build/gantry-native-runtime/<session>/bin/swift
```

Alternatively the controller can execute just
`test --parallel --num-workers 1 --disable-swift-testing --filter
TypingIndicatorContinuityTests.testReceivePreservesOriginAndAdvancesPhases --xunit-output
.build/msgr-11-152/pre-fix.xml` using that adapter, retain its combined output in the main worktree's
`.build/msgr-11-152/pre-fix.log`, await its terminal status, and call
`python3 scripts/typing-indicator-continuity-proof.py --verify-red --exit-code <status>` in the main worktree.
Before each direct execution, remove the baseline copy's old `pre-fix.xml` and `continuity-frame-trace.json`;
`--pre-fix-red` does this automatically.

Only a terminal Swift test assertion-failure status (1) with the named origin, shimmer and dots assertions failing
qualifies as red. Signal/timeout exit statuses do not qualify.
The verifier rejects missing/extra tests, skips, infrastructure errors, timeouts, stale XML and absent frame traces.
Both artifacts must postdate preparation, and the runner removes both before each execution.
It also checks the actual trace shows nonzero live elapsed time, equal live/fade timestamps, and a fresh origin with
reset phases. Compilation failure alone cannot satisfy it. Accepted evidence is copied to `pre-fix.xml` and
`pre-fix-frame-trace.json`, with `proof.json` reporting `verified: true`. Preparation and failed proof attempts leave
`verified: false`. A successful red-only run is explicitly labelled `scope: pre-fix-red-only` and cannot stand in
for the combined proof. Green and red execution and validation of their receipts remain controller-owned.

Existing iOS rendering, VoiceOver announcement and spacing suites remain CI regressions. These macOS measurements
do not claim executed iOS VoiceOver behavior. The receive fixture enters at the post-decryption store boundary;
attachment download and decryption failures are outside this change.
