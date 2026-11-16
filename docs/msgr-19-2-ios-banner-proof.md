# Foreground message banner — MSGR-19.2-IOS

`DeliveryModel.newText` branches to one foreground banner while active. It uses the same committed message ID as
the inactive `LocalMessageNotifier` path. There is no second decrypt, foreground profile wait, or media download.
`MessageStore.inAppBannerMessage` reads display metadata and applies the notification preview exclusions. It keeps
muted-group mention matching inside storage, using the current own roster name and case-insensitive `@name` rule.
Unreadable preferences hide text; missing metadata suppresses presentation. Extension-notified messages are deduplicated.

`ShellView` applies `InAppBannerHost` (one protected overlay) inside the unlocked tabs branch. It clears on scene inactivity, authentication,
calls (including minimized calls), and leaving the tab shell. `MainTabView` combines the selected tab/path with actual
conversation appearance. A retained conversation stack is not proof that its transcript is visible.

`InAppBannerModel` serializes metadata lookups, invalidates suspended work when context/privacy changes, groups by
conversation ID, routes to the latest local message ID, and keeps one four-second deadline. Expiration and the rendered
line share a monotonic clock. Held contacts preserve remaining time; cancelled/replaced timers cannot dismiss a new
generation. Open, Dismiss and upward drag have separate actions. All speech and accessibility copy uses the sanitized
presenter. The low-priority announcement requests polite speech. Actual VoiceOver behavior needs device observation.

The card follows the left phone pane of `design/msgr/InAppNotification.dc.html`, through additive `MsgrDesign` tokens.
The close artwork remains 36 pt in a 44 pt target. The overlay has its own `msgrSensitiveBar` registration.

## Timer border follow-up — MSGR-11.160-IOS

The bottom-leading timer overlay is inset vertically by `Metric.border` (1 pt). Its full 2 pt accent band sits above
the opaque inside border; its horizontal progress width and the card's rounded clipping are preserved.
`testTimerLineRetainsTwoVisiblePointsAboveBorder` uses the existing encrypted relay and stationary hand clock with
system Reduce Motion off and screenshot blocking off. It waits for relay completion, measured entry completion and
full/half timer-width geometry before capturing each phase. At three interior columns it checks contiguous accent
rows for 2 pt of visible thickness (within one physical pixel), followed by a distinct 1 pt border. It also rejects
indistinguishable reference colors, checks the rounded corners for accent leakage and the half-progress tail for
surface color. Screenshot scale is derived from physical image width and app bounds. Screenshots and JSON with card
bounds, scale, per-column sampled colors, row indices/counts and measured heights are retained as xcresult attachments.

The implementation step did not execute preparation, the pre-fix RED proof, compilation, lint, formatting or simulator
tests: the controller owns those commands in this sandbox. RED/GREEN rendering evidence and the changed-file
regressions remain pending controller execution on iPhone 15 / iOS 17.5; no execution result is claimed here.

## Automated proof inputs

The DEBUG-only `-msgr-ui-test-in-app-banner` launch opts into real Signal identities/sessions and sender-key group
traffic over an in-process fake HTTP relay. It uses the launch's receiver database and keychain. Preparation warms
sessions and sender-key distribution before timed ingress. Delivery goes through `DeliveryCoordinator.handle`, the
same handler used by the socket, and its real callback after commit. Received message rows are never inserted by the
fixture. Normal UI-test launches continue to disable live delivery. No external relay, APNs registration, permission
prompt, or new receiver database is involved.

Additional opt-in arguments:

- `-msgr-ui-test-banner-clock`: a hand-controlled monotonic clock; advancing wakes the actual expiration sleeper.
- `-msgr-ui-test-banner-previews-off`: writes the real Show message text preference before readiness.
- `-msgr-ui-test-banner-screenshots-off`: turns off capture blocking for visual inspection only.
- `-msgr-ui-test-banner-screenshots-on`: preserves blocking for paired screenshot protection assertions.
- `-msgr-ui-test-banner-advance-while-held`: advances eight clock seconds only after actual touch-down and captures
  a rendered window frame while contact remains held. The screenshot is returned through the DEBUG probe for attachment.
- `-msgr-ui-test-banner-during-call`: sends encrypted relay messages when the real call presentation enters the
  full-screen and minimized states, without requiring a tap on the covered shell.

Readiness, committed callback completion, rendered layout, held-frame capture and clock expiry each have their own
signals. Tests use bounded expectations. Input press duration describes real user input, never an asynchronous wait.
`banner-layout-latency` measures relay ingress to a display-link observation of an onscreen, nontransparent banner
using the same process monotonic clock. Calibrate that observation against the simulator frame/screenshot artifacts
before treating a passing timing assertion as authoritative first-visible-frame proof.

The source-readiness repair moves all four entry easing coordinates into `InAppBannerMetric`, citing the HTML's
`cubic-bezier(.2,.9,.3,1.2)`. `testEntryAndTimerLineFollowClock` now retains display-link samples of the actual
presentation tree throughout entry, including offscreen frames, and waits for three frames at rest. It compares the
measured trajectory and overshoot with the reference curve and checks the measured settling duration against 320 ms
with a two-frame tolerance. Only render-start phase is fitted, within two 60 Hz frames; duration and easing are fixed
by the reference. Reduce Motion checks those same samples for immediate final placement. Sampling publishes its
result once after settling or a one-second diagnostic bound, rather than updating the observed view on every frame.

The app-hosted layout test now crops the title, `now` and body from the rendered card. At standard Dynamic Type it
compares their pixels against independently hosted reference `Text` using the bundled semibold 15 pt and regular
12/14 pt faces, single-line truncation and two-line body limit. It uses the labels' own layout signals followed by
synchronous rendered-hierarchy capture, with a hand clock keeping the banner alive. Actual/reference crops and
normalized ink errors are attached; calling the font helpers alone no longer supplies the typography evidence.

## Acceptance repair: first simulator run (iPhone 15, iOS 17.5)

The first execution of `MsgrUITests/InAppBannerUITests` failed every test at launch: `banner-relay-state` never
reached `ready`. These fixture defects only appear in the running app (the macOS `InAppBannerUITestRelayTests` drive
the relay without SwiftUI and passed). Each one was found from a failure message the fixture now reports, not inferred:

1. `prepare()` ran in the probe's SwiftUI `.task`. SwiftUI cancels that task when it rebuilds the overlay during
   launch, and `URLSession.data(for:)` honours the cancellation. The fake relay answered the peer's
   `GET /v1/keys/<aci>/*` with 200, then the load ended `NSURLErrorCancelled` (-999) and became
   `MessageSendFailure.network`. Preparation now runs in an unstructured task owned by the fixture.
2. The probe's first `.task` can run before the shell builds the fixture's `DeliveryModel`, so preparation never
   started (`state 'starting'`). `makeDelivery` now starts it too, so whichever comes second starts it.
3. Every action was a `Button` inside a 1 pt-wide, 1 pt-font stack, so XCUITest taps never reached it (`state 'ready'`
   after a tap). Actions are now clear 44 pt targets, the `UITestCallProbeView` pattern, lifted above the tab bar.
4. The shell can build its services twice. The second `makeDelivery` replaced the prepared receiver box, so a send
   threw `CancellationError` from the empty box. The fixture now keeps one `DeliveryModel` per process, as
   production's `DeliveryHub.current` does.

`banner-relay-failure` (DEBUG probe) names the relay step and the fake routes served when preparation fails or stalls.
AC4 also gains `testSingleBannerWithoutInputExpiresAtFourSeconds`: one banner, no further input, still shown at
3.999 s on the hand clock and gone at 4 s.

## Controller checks to run

The implementation step ran only the targeted SwiftPM unit/storage/relay tests (`swift test --filter InAppBanner`),
SwiftLint and SwiftFormat on the touched files. No simulator run or baseline RED run was executed; all UI and
acceptance results remain **pending**, including deferred original observations. Source/fixture coverage is not a
passing observation.

Target U at `InAppBanner` (shell model/presenter/delivery, storage and encrypted-relay tests). R must retain and execute
the unchanged LocalMessageNotifier, notification/preview/profile-title, notification tap, extension/deduplication,
delivery, mute and attachment regression suites named in the approved plan. UI selection includes
`MsgrUITests/InAppBannerUITests` and app-hosted `MsgrAppTests/InAppBannerLayoutTests`, plus affected navigation,
notification-tap and call-minimize tests. The UI policy maps only banner-specific files (`*InAppBanner*` in the shell
and design, `MessageStore+InAppBanner`, the relay) to the banner suite; shared files such as `ShellView` and
`DeliveryModel` stay unmapped, so an edit to them still reports an `unmapped-or-shared` coverage gap. The workflow's
complete gate remains separate and authoritative.

Also include `MessageStoreDeliveryTests` in the targeted regression selection: notification and banner preview
lookups now share the same SQL helper, and its existing attachment/blank/system/outgoing exclusion tests must run.

Expected artifacts: unit XML; UI xcresult with measured latency, phone frame JSON, accessibility trees, paired protected
and unprotected screenshots, entry trajectory JSON/measured duration, actual/reference label crops and the held-contact
frame. The pre-fix RED receipt was not produced because execution was
reserved to the controller. Preserve this as unproven baseline history; do not manufacture a RED pass or claim a fixture
establishes the original observation. Simulator animation timing, actual rendered font/layout details, cached-avatar
variants, process log capture, physical-device VoiceOver speech/noninterruption and final acceptance remain pending
their actual observation. A token or announcement-request assertion alone does not establish these observations.
