# MSGR-4.13-IOS: messages after overscroll and relayout — reproduction, cause and proof

Simulator and macOS XCTest evidence, not a trial on a physical device.

## Summary

- **Reproduced on iOS 18.5 (iPhone 16), not on iOS 17.5 (iPhone 15).** On iOS 18.5 a slow drag into the history —
  finger moving at 250 pt/s, held 0.3 s before it lifts, so no fling — was pulled straight back to the newest message
  every time: the list kept showing "Mixed history 78…83" after 40 such drags and the older messages could not be
  reached. Fast flicks did scroll. All three relayout regressions failed on iOS 18.5 this way and passed on iOS 17.5.
- **Cause (demonstrated layer: the scroll coordinator's re-pin).** With `ConversationScrollCoordinator`'s follow
  requests disabled (a temporary experiment), the same drags scrolled and the AC3 test passed on iOS 18.5; disabling
  the bubbles' swipe-to-quote gesture instead changed nothing. The re-pin that fires with no keyboard and no resize is
  MSGR-4.12-IOS's settle on drag release (`ConversationScrollState.dragChanged(false)`: "a drag that ends within the
  tolerance of the bottom settles onto it"), and it judged the release from the last sample of the 1 pt bottom
  sentinel. That sentinel lives in the `LazyVStack`; once a drag carries it out of the viewport its samples stop, so the
  last one can still read "at the bottom" — this staleness is **inferred, not traced**. On iOS 18+ the re-pin is
  `ScrollPosition.scrollTo(edge: .bottom)`, which works (a fling escaped it only because the edge scroll is ignored
  while the list decelerates); on iOS 17 it is a proxy scroll to the unlaid-out sentinel, which does nothing — hence
  green there.
- **Fix.** The drag probe (`ScrollDragProbe`, which already listens to the list's `UIScrollView` pan) now reads the
  scroll view's own distance from the end of the messages at the release, and `dragChanged(_:distanceToBottom:)` judges
  the release from it. MSGR-4.12-IOS's policy is unchanged: a release within 44 pt of the end still settles onto it;
  one in the history no longer does. The later edge-only iOS 18 follow change is recorded separately below; model retention is unchanged.
- **Relation to the user report:** the report says messages "disappear while scrolling". A reader's place being yanked
  back to the newest messages on release is one way that is seen; whether it is the user's exact sequence is not
  known (their sequence was never available), and the original reproduction did not observe blank viewports or lost rows. Separate later failures are recorded below.

## The four layers the ticket asks to tell apart

| Layer | How it was examined | Result |
|---|---|---|
| Stored ids | `MessageStore.snapshot` after each event (`ConversationRelayoutModelTests`) | every id stays, in order — no data loss |
| Model row ids | `ConversationModel.rows` after each event (same tests) | every id stays, once, in order |
| Row publication | `withObservationTracking` across a typing snapshot and its 15 s expiry | nothing the list reads is re-published (`@Observable` skips equal `Equatable` assignments on Swift 6.2+) |
| Laid-out frames / visible cells | `ConversationRelayoutUITests`, settled accessibility snapshots | iOS 18.5: list pinned to the newest rows after slow drags (fixed); iOS 17.5: green |

## The fixture

`-msgr-ui-test-scroll mixed` (DEBUG only, `ConversationFixture.seedMixedHistory`) seeds, after the artboard chat, 84
rows cycling through seven shapes: a one-line incoming text, a three-line outgoing text, a reply quoting it, a system
line, a long wrapping paragraph, an incoming image placeholder (`pending`, never fetched) and a one-line outgoing text.
Every body starts "Mixed history <n>"; no row has an expiry or a view-once file; "Mixed history 83", the newest, is
outgoing and pending. In that launch the composer texts `ui-test-event typing`, `ui-test-event typing-stop`,
`ui-test-event status` and `ui-test-event attachment` are applied in place instead of sent
(`UITestConversationMessaging.Event`): Mara starts and stops typing, the pending row turns Sent, each pending placeholder becomes a real photo sealed through `EncryptedAttachmentStore`. The mixed fixture's model
and typing event use the same advancing `UITestConversationClock`, based on elapsed time from the fixture date. The UI
tests let the production 15 s timer expire without sending a stop event, and measure the same attachment bubble's
positive height before and after loading (a change over 10 pt). The bare `-msgr-ui-test-scroll` launch of
MSGR-4.11 / 4.12 keeps its existing clock and receive-command behavior.

## The regressions

`UITests/MsgrUITests/ConversationRelayoutUITests.swift`, each assertion on one settled accessibility snapshot
(`RelayoutLayout`): at least one message drawn, no stretch of the list taller than half its height without a message,
no row drawn twice; `reach(_:)` fails when a message never comes on screen within 40 drags.

- **AC1** `testRepeatedOverscrollAtBothEndsAndReversalsLeaveMessagesDrawnAndReachable`: three rounds of flinging to
  each end, overscrolling it twice, reversing and overscrolling again; then slow sweeps reach the first and the last
  mixed message and draw every row in between.
- **AC2** `testTypingStatusAndAttachmentChangesDuringScrollingKeepEveryRowReachableOnce`: the scroll / reversal / bounce
  cycle with the typing row up, after it went, after the status change and after the attachment change; slow sweeps
  then reach all 84 rows.
- **AC3** `testNavigatingAwayAndBackAfterScrollingAndAKeyboardDismissalShowsMessages`: back to the chat list and in
  again (no relaunch) after scrolling into the history, and after an interactive keyboard dismissal there.

macOS: `ConversationScrollStateReleaseTests` (the release judged from the measure; the 44 pt settle kept; the
fallback without a measure; a later resize keeps the reader's place), `ConversationRelayoutModelTests`,
`UITestScrollModeTests`.

## AC4 proof

```bash
make xcodeproj   # once: xcodegen must be installed
bash scripts/overscroll-regression-proof.sh        # BASE cb2e9aa; iPhone 16, iOS 18.5 by default
```

The pre-fix tree is this checkout with `ConversationScrollState.swift` and `ConversationView+Scrolling.swift` from
BASE (and `ConversationScrollStateReleaseTests.swift`, which calls the fixed API, removed); the fixture and the UI tests
stay. Result bundles: `.build/overscroll-proof/{prefix,fixed}.xcresult` (gitignored, regenerated by the script).

| | |
|---|---|
| Simulator | iPhone 16, iOS 18.5, `platform=iOS Simulator,name=iPhone 16,OS=18.5` |
| Xcode | 26.6 (17F113) |
| Base (pre-fix) | `cb2e9aa` |
| Committed artifacts | `docs/evidence/msgr-4-13-ios/ios18.5-prefix-tests.json`, `ios18.5-fixed-tests.json`, `summary.txt` |

## Historical result (2026-10-18, before the stronger expiry/height assertions)

| Test | iOS 18.5 pre-fix | iOS 18.5 fixed | iOS 17.5 base |
|---|---|---|---|
| `testRepeatedOverscrollAtBothEndsAndReversalsLeaveMessagesDrawnAndReachable` | Failed | Passed | Passed |
| `testTypingStatusAndAttachmentChangesDuringScrollingKeepEveryRowReachableOnce` | Failed | Passed | Passed |
| `testNavigatingAwayAndBackAfterScrollingAndAKeyboardDismissalShowsMessages` | Failed | Passed | Passed |

Every pre-fix failure reads "message N never came on screen after 40 drags: … mixed 78…83" (exact messages in
`summary.txt`). The iOS 17.5 column is the base code with this ticket's fixture and tests
(`docs/evidence/msgr-4-13-ios/ios17.5-tests.json`).

**Existing regressions, one command (`make regressions`).** `make unit-regressions` runs the macOS suites by name
(`swift test --filter`: expiry — `ExpiryRuleTests`, `MessageStoreTimerTests`, `MessageStoreTimerFollowUpTests`,
`MessageStoreAttachmentTimerTests`, `ExpiryJobTests`, `AttachmentExpiryTests`, `AttachmentTimerTests`,
`TimerUpdateTests`, `TimerPresenterTests`, `TimerModelTests` and `TimerStyleTests`; view-once — `LocalConversationAttachmentAccessTests`,
`ConversationModelAttachmentTests`; send/receive — `MessageStoreTests`, `MessageStoreDeliveryTests`,
`EnvelopeProcessorTests`, `MessageRoundTripTests`, `ConversationModelTests`, `ConversationRelayoutModelTests`;
protected screens — `GroupInfoSheetsSensitiveTests`). `make uitest-regressions` runs, on iPhone 16 / iOS 18.5 by
default (the OS where the changed release path scrolls), `ConversationRelayoutUITests`, `ConversationScrollingUITests`
(send-follow), `ConversationNewMessageUITests` (send and receive from history), `ConversationUITests`, `ConversationAttachmentUITests` (view-once), `PrivacyUITests` and the two
app-hosted protected-screen suites: `SecureContainerTests` (new: a scrolling list is hosted in the secure text field's
capture-excluded canvas while Block screenshots is on, and the same view moves out and back when it is toggled) and
`AppSwitcherShieldTests`, plus the eight `RelayoutSettlingTests` oracle controls. Override the OS with `REGRESSION_IOS_VERSION` / `REGRESSION_SIMULATOR`.

**Existing regressions with the fix, iPhone 15 / iOS 17.5:** 22 of 22 passed — `ConversationScrollingUITests` (6,
MSGR-4.11 / 4.12 keyboard, draft, reply and send-follow), `ConversationRelayoutUITests` (3), `ConversationUITests` (6:
the seeded conversation, controls, Verify, the disappearing-messages timer screen, pins),
`ConversationAttachmentUITests` (2: view-once opens once, voice message) and `PrivacyUITests` (5: app lock, default
timer, …). Artifact: `docs/evidence/msgr-4-13-ios/ios17.5-regression-tests.json`. This historical run did not include the
app-hosted protected-screen suites or the iOS 18.5 keyboard regressions; it is not the recovery's final gate.

## Recovery verification (2026-10-19)

The typing-expiry test failed before the advancing-clock correction: the row remained after the bounded 20 s wait
(`.build/typing-expiry-before-fix.xcresult`). It passed after the correction. The unchanged AC3 test and its historical
pre-fix/fixed artifacts above retain the screen-level proof of the diagnosed release re-pin.

### Unresolved intermittent reachability

The stronger photo-height case exposed a separate intermittent reachability failure. Complete iOS 18.5 regression
run `c48352c66fb249658bd054fd6f8472d0` passed 29 of 30 tests with zero skips; the photo-height test failed at its
post-height sweep because row 83 remained unreachable after 40 drags while rows 79–82 stayed visible. This is a real
failure, and the diagnosed release-distance correction above does not establish its cause or resolution.

Later bare-image and restored-Button controls both failed, at the final slow sweep rather than that earlier
post-height sweep. They do not establish the Button as the cause. Passive model, pan and row-frame diagnostics
subsequently passed, but a control without the row probe also passed; observer influence was not established.
Model and published snapshots contained row 83 in the diagnostic observations. Detached row probes did not provide
valid visible-frame evidence. These observations do not prove why row 83 was unreachable in the failing runs.

All temporary diagnostics were then restored to their exact original shipping bytes, with hashes verified and the
diagnostic versions preserved separately. On that uninstrumented shipping tree, the unchanged narrow iOS 18.5 test
passed once (301.9 seconds) and strict lint passed. Restoring diagnostics and observing a pass do not explain or fix
the intermittent failure. No additional rendering correction is claimed. Failure bundles and diagnostic evidence
remain preserved locally under the recovery evidence directory and `.build/`.

### Current-base verification

The earlier recovery was based on `6f63c4c25729977346635fac7d8684eedb06d98b`; its results are historical. The
preserved feature changes were subsequently integrated with main `11fdae38bceaff0335d78fb441ec31a2f47cfe79`, keeping
main's receive-flow fixture and new-last-row follow together with this ticket's mixed fixture and release-distance
fix. An intermediate integration used main `56c9e5753b8fbcf108d0dcf473feed67ee9ccc54`, including the reviewed voice-call and app-workspace changes. The final base is recorded with the fresh verification results. Complete final-source verification results and immutable receipts are recorded in the PR and lane journal; the historical runs above do not substitute for those results.

```bash
make unit-regressions
make uitest-regressions REGRESSION_RESULT=.build/recovery-regressions.xcresult
make gate
```

The named UI command uses iPhone 16 / iOS 18.5 and includes new-message receive cases, mixed-history relayout,
keyboard, expiry/view-once, and both app-hosted protected-screen suites. The full gate uses iPhone 15 / iOS 17.5.
Both complete runs are required on the final source. If the reachability failure recurs, acceptance retries stop and
diagnosis resumes. Any acceptance review must consider the actual results alongside the unresolved reliability
finding; a later passing run alone does not establish a cause or support a claim that every failure was fixed.
The original user's exact sequence and a physical-device trial remain unverified.


### Settling-oracle correction

The old relayout helper discarded the result of `ConversationScrollingScreen.settled` and read a different
accessibility snapshot for its assertions. The underlying waiter could also report successful settling after three
identical empty layouts. Replaying the exact old waiter and rounding-function bodies with repeated empty geometry
returned success; the regression expectation rejected that result (exit 1). This is a scripted oracle regression,
not a claim that a native blank viewport recovered on its own.

`RelayoutSettling.wait` now owns one monotonic 15-second deadline and one snapshot sequence. Three consecutive
snapshots must agree to the existing half-point tolerance and have positive message coverage under the existing
half-viewport gap limit. The stability key includes the list, composer, header, on-screen keyboard, window and
partially visible message frames. The helper returns the exact snapshot that qualified. Snapshot reads that finish
after the deadline cannot succeed. Empty or unavailable snapshots reset stability; deadline expiry fails the test.
The first empty observation and the last 20 timestamped samples remain attached as evidence. No extra scroll,
reload, keyboard action or product delay is added.

Eight pure tests exercise the actual waiter: repeated empty layouts expire; stable drawn layouts succeed with
duplicate evidence intact; an intervening empty layout resets stability and remains in evidence; missing snapshots
or insufficient coverage expire with bounded history; a late read cannot succeed; an oversized partially visible
bubble counts as rendered; composer changes reset stability; zero-width layouts or zero-area frames cannot qualify.
The 40-drag reach limit, first/last checks, store/model ID retention and duplicate assertions are unchanged.

Later diagnostics observed a ready model with all 88 fixture IDs while the public native scroll subtree contained
only the probe and scroll indicator. Those observations establish missing native row views at the recorded instants,
not the SwiftUI internal cause or how long the condition persisted. The target-layout and post-hide-command
suppression A/B/A experiments were inconclusive: their reversed controls also passed. A single failure-only
persistence-observer run passed and consequently produced no failure-duration evidence. All temporary row, model,
command-order and native-hierarchy probes, launch flags, suppression logic and experimental layout modifiers were
archived and removed before the oracle regression run. The release-distance production fix above remains separate
from this test-contract correction; no fix for SwiftUI's internal rendering mechanism is claimed.

## Historical scroll-target diagnostic (separate from endpoint failures)

On iPhone 16 / iOS 18.5, one actual baseline, one single-modifier change and one exact reversal produced
**A red → B green → A red**. The only B change was `.scrollTargetLayout()` on the `LazyVStack`.
After real completed drags from the newest message into history, fresh idle telemetry had no intervening
programmatic command. All partially intersecting native bubble/system IDs were retained in one coherent snapshot.
A reported nil `viewID` in 50 observations; B reported `mixed-history-39`, which the native snapshot contained;
the exact A reversal reported nil in 53 observations. All three commands left their source hashes unchanged.
The command, OS, hashes, nonces and qualifying observations are in
`docs/evidence/msgr-4-13-ios/scroll-target-registration.json`.

The recovery introduced an internal ID-tracking witness and DEBUG probe for this diagnostic. That contract is
not a ticket acceptance criterion. Registration enabled valid bound IDs but also caused three existing keyboard /
history regressions; its exact reversal passed all three. Nil and top size-change overrides and an explicit top
binding anchor did not resolve them. A validated failing capture retained bound ID 61 while the native offset moved
630 pt, with no application follow command in the measured interval. Its direct telemetry and layout snapshots were
adjacent reads, not simultaneous geometry; SwiftUI's internal algorithm remains unproved.

Historical candidate F removed the experimental registration, ID-tracking witness, probe and flags. It uses
`ScrollPosition(edge: .bottom)` (default ID type `Never`) and keeps the last-message task's installation yield and
bottom command; iOS 17's ID-first proxy path and all coordinator decisions remain unchanged. This is a supported
edge-position contract, not an assertion that automatic ID tracking is required for visible messages. Candidate
proof must exercise the existing iOS 18 resize, send/receive-from-history, newest-message, relayout and pin cases.
Candidate F passed all 11 selected existing cases with zero failures and zero skips on iPhone 16 /
iOS 18.5, including send and receive from history, the original typing/status/photo-height case, all six scrolling
cases and pin navigation. Source hashes were unchanged. B and its exact A reversal selected three resize cases
(0/3 then 3/3 passed); C/D/E selected five cases (2/5, 1/5, 2/5 passed). F is an eleven-case selection. Exact
commands, run IDs, source hashes, names, durations and the validated adjacent-read diagnostic are recorded in the
evidence JSON. Those targeted counts did not establish release. Later formal failures and H verification are recorded below;
complete release results belong with the fresh PR and journal evidence.

Two earlier diagnostic builds never executed a measurement (iOS 26-only coordinate properties, then the Swift 6
rectangle-string API rename); their compile-failure receipts are retained as incomplete evidence.

**Endpoint causality remains unresolved.** This registration regression does not discharge the three historical
40-drag failures to reach row83. One exploratory AC2 run with registration passed in 285.652 s, followed by
the diagnostic registration witness; source hashes were unchanged. A bounded smaller A run deliberately omitted the
typing/status/fast cycles and used the same real photo-height helper, then slow sweeps to 0 and 83 tracking all 84 IDs.
It passed in 133.185 s on iPhone 16 / iOS 18.5 without target registration: **inconclusive for historical endpoint
causality**, not a pre-fix red. The experiment stopped after that single A; no conditional B or retry search ran.
The exact command and result are in the same evidence JSON. No failure hierarchy was captured because neither case
exhausted its reach budget. The focused case remains as coverage and future triage.

An exhausted reach records its existing immutable layout before the original assertion; only test teardown queries the full AX tree.
Thus a diagnostic query failure cannot replace the already recorded original failure. Teardown timestamps distinguish
that later hierarchy from the failure-time settled snapshot. No diagnostic adds scrolling or a retry.


## Formal recurrences and candidate H

F's named units passed102, but its formal default nine-suite iOS18.5 run passed41, failed1 and skipped0.
Original AC2 exhausted40 drags reaching83: rows79–82, four frames, gap13 and no duplicate. Teardown AX began
about27ms later and queried for about69ms; it lacked83 and reported100% scroll indicators. This does not prove
failure-time model/storage presence or directly measure native content size. The formal failure remains valid.
One isolated failure-only diagnostic passed, followed by one original default-context diagnostic passing42.
Neither produced a failure-time model/native capture. Both stopped as inconclusive; all temporary probes were removed.

G added only target registration to F's edge-only position. Its formal default run passed41, failed1 and skipped0:
all five relayout cases passed, but OpeningAndRepeatedSends lost initially visible83 after keyboard show and failed
its unchanged eight-second wait. One unchanged narrow control passed; that experiment stopped as inconclusive,
without the conditional reversal. G was rejected. These failures are retained, not replaced by subsequent passes.

H keeps the edge-only position and removes G's registration. Both existing iOS18+ follow tasks first use their
current ScrollViewProxy to realize lastMessageID, then yield before the existing bottom-edge command. The last-ID
task rechecks cancellation; the request task also rechecks follow/request/drag admission. The final edge command is retained because a prior iOS26.2 sentinel-only proxy
request issued without moving the offset. The iOS17 branch is byte-identical; coordinator policy,44pt tolerance,
original assertions,40-drag limits and keyboard waits are unchanged. No internal-ID witness or temporary probe remains.
Explicit semantic last-row realization is a best-reading candidate; the historical endpoint's internal cause remains
unproved. Neither platform documentation nor a passing run establishes that cause.

On integrated main23a01f4, H passed all five selected original new-message/newest-keyboard cases on iPhone17/iOS26.2
with zero skips. Its subsequent DEFAULT nine-suite iPhone16/iOS18.5 run passed all42 with zero failures/skips,
including all five relayout, six scrolling, three new-message, eight oracle and four protected-screen cases.
Each run left source unchanged. The evidence JSON records exact case names, results, durations, receipts and source.
Fresh named units, the full17.5 release gate and all-AC Astra review must bind the final documented tree separately.
The original user's exact sequence and physical-device behavior remain unverified.


## Full iOS 26 CI recovery

PR48 head `3ec7d23` passed its local release gate, then full iOS 26.2 CI failed three original relayout
reachability cases and the oldest-message keyboard-dismissal case (87 passed, 4 failed, 1 existing live opt-in skip).
The earlier five-case 26.2 selection did not cover those failures. These failures remain valid evidence.

The unchanged original navigation/keyboard case reproduced on iPhone 17 / iOS 26.2. Changing only the position ID type
did not help. Removing only the bubble's simultaneous-gesture attachment passed; restoring exact original bytes
and modes failed again. This supports a bubble-gesture contribution to that case, not SwiftUI's internal algorithm.
On iOS 26 the bubble now uses a represented directional UIKit pan, converter-based coordinates and simultaneity
only with the actual native scroll pan. Current eligibility and callbacks govern a once-only quote. Cancellation
and disable clear the offset. Existing 16 pt visual activation,44 pt quote threshold/clamp and animation remain;
older systems retain the legacy gesture.

That correction passed the original case and46/47 of the first full iOS 26 selection. A link test stalled during
scroll-idle waiting before any URL tap. Other controlled passes and failures did not isolate its internal cause.
A proposed estimated ScrollGeometry mapping was rejected after native calibration disagreed by 1,559 pt at keyboard
dismissal; adjacent-read measurements independently exposed a representation mismatch. It was not shipped.

The final iOS 26 path resolves the existing footer anchor and viewport with one parent GeometryProxy. Its signed
distance is footer.maxY minus viewport.maxY, without estimated content height or a second padding/inset adjustment.
Missing, foreign, duplicate and invalid geometry remains optional; the existing policy handles missing samples.
The iOS 17/18/mac path, scroll commands,44 pt policy and original assertions and budgets remain unchanged.

Native calibration compared complete rectangles before derived distances. Four required positive settled
checkpoints agreed within 0.5 pt; history had a fresh missing anchor, null sample and detached native marker.
All 259 callbacks were retained, including transient disagreements. Adjacent reads were not simultaneous; settled
insets were zero. The temporary marker may affect realization, so all diagnostic hooks and the marker were removed
before the D+L selections preceding the compatibility correction below. Both passed 47/47 with zero skips on iPhone 17 / iOS 26.2 and
iPhone 16 / iOS 18.5: all 42 default cases, three existing link cases and two gesture checks. No existing test file was
changed in this recovery patch. Exact commands, source identities, durations, negative controls and calibration
limits are recorded in `docs/evidence/msgr-4-13-ios/ci26-scroll-recovery.json` and `ci26-anchor-calibration.json`;
older evidence remains byte-identical.

These runs support the resulting behavior and calibrated coordinate mapping; they do not prove the intermittent
hang's internal cause or the original user's physical-device sequence. Final documented-tree named-unit/full iOS 17.5
receipts, Astra all-AC/release review and exact-head CI/Reviewer approval belong to PR48 and the canonical journal.


## iOS 17.5 coordinator metadata compatibility

The first documented D+L full release gate failed despite 1,216 host tests (two existing opt-in skips) and
79 UI passes plus one existing live opt-in skip. Its 14 app-hosted tests never executed: XCTest's Objective-C
class enumeration crashed while realizing the nested pan coordinator metadata. One unchanged-source, app-hosted-only
reproduction selected the same 14 tests and produced the same single bootstrap error; this was not 14 test failures.

Both crash images match the retained framework UUID. The coordinator metadata completion calls a weak external
CoordinateSpaceConverter metadata accessor absent on iOS 17.5; Apple documents that type from iOS 18. A view's iOS26
availability guard does not prevent XCTest from realizing every Objective-C class. The delegate is now a file-scope,
availability-neutral NSObject storing a velocity closure and quote flag. Only the iOS26 representable captures the
converter value; every update replaces the closure. It captures no Context, self or coordinator. Gesture behavior,
anchor mapping, legacy paths, original assertions and budgets are unchanged.

The same 14 app-hosted tests now pass on iPhone 15 / iOS 17.5. Four host predicate/anchor checks and the six-case
iOS26 gesture/link/navigation selection pass. Fresh uninstrumented 47-case selections pass with zero skips on both
iPhone 17 / iOS 26.2 and iPhone 16 / iOS 18.5 against the compatibility-corrected source. The earlier D+L selections
remain historical evidence. Exact identities, commands, receipts, before/after source hashes and binary proof are
recorded in `docs/evidence/msgr-4-13-ios/ci26-coordinator-compatibility.json`.

At this evidence-capture stage, final documented-tree named-unit/full iOS17.5 results, Astra all-AC/release review
and exact-head CI/Reviewer approval must still follow. Final receipts and verdicts belong to PR48 and the canonical
journal; the compatibility checks alone do not authorize release.

## Attended recovery validation, 2026-10-22

The named unit filter now includes the actual `TimerPresenterTests`, `TimerModelTests` and
`TimerStyleTests` classes. The previous `TimerScreenTests` token matched a filename, not a test class.
An actual-class filter check failed before this correction and passed afterwards.

`make regressions REGRESSION_RESULT=.build/recovery-regressions-20261022.xcresult` completed with exit 0:
119 named unit tests, four protected-screen app-hosted tests and 38 UI tests passed on iPhone 16 / iOS 18.5.
This includes all five relayout cases: measured attachment height, navigation and keyboard dismissal,
repeated overscroll, timer-driven typing expiry without a stop event, and combined live relayout changes.
The managed producer receipt is recorded as AC4 `recovery-regressions` in the ticket's canonical journal.
The full release gate, final acceptance review and exact-head approval remain separate release requirements.
