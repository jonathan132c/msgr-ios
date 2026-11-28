import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrProtocol
import MsgrStorage
import Observation
import SwiftUI

#if DEBUG
    struct InAppBannerEntryFrame: Codable {
        let seconds: TimeInterval
        let y: Double
        let opacity: Double
    }

    /// Opt-in encrypted fixture; the probe remains outside the unlocked subtree so locked delivery is exercised.
    @MainActor
    @Observable
    final class UITestInAppBanner {
        static let shared = UITestInAppBanner()
        nonisolated static var isRequested: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-in-app-banner")
        }

        private(set) var state = "starting"
        /// Why preparation or a send failed; read only by the UI test's failure message.
        private(set) var failure = ""
        private(set) var completed = 0
        private(set) var notificationAttempts = 0
        private(set) var ingress: TimeInterval = 0
        private(set) var firstLayout: TimeInterval = 0
        private(set) var heldFrames = 0
        private(set) var heldScreenshot = ""
        private(set) var timerWidth: CGFloat = -1
        private(set) var cardWidth: CGFloat = 0
        private(set) var announcement = ""
        private(set) var openedConversation = ""
        private(set) var entryFrames = ""
        @ObservationIgnored private var entryStarted: TimeInterval = 0
        @ObservationIgnored private var entrySamples: [InAppBannerEntryFrame] = []
        @ObservationIgnored private var settledEntryFrames = 0
        @ObservationIgnored private var advancedWhileHeld = false
        @ObservationIgnored private var callStates: Set<String> = []
        @ObservationIgnored private var box: InAppBannerReceiverBox?
        @ObservationIgnored private var preparation: Task<Void, Never>?
        @ObservationIgnored private var delivery: DeliveryModel?
        @ObservationIgnored let handClock = InAppBannerTestClock()

        /// `-msgr-ui-test-banner-screenshots-off` turns Block screenshots off in the throwaway store, so visual
        /// captures of the banner are not blacked out; the protection proofs launch without it.
        nonisolated static func seedScreenshotPreference(
            into database: MsgrDatabase, arguments: [String]
        ) throws(MsgrStorageError) {
            guard arguments.contains("-msgr-ui-test-in-app-banner"),
                  arguments.contains("-msgr-ui-test-banner-screenshots-off"),
                  !arguments.contains("-msgr-ui-test-banner-screenshots-on") else { return }
            let store = PreferencesStore(database: database)
            var preferences = try store.read()
            preferences.blockScreenshots = false
            try store.write(preferences)
        }

        /// One per process, like production's `DeliveryHub.current`: the shell can build its services more than once
        /// (launch, then recovery), and a second model would orphan the prepared receiver and the banner it feeds.
        func makeDelivery(environment: AppEnvironment, credential: DeviceCredential) -> DeliveryModel {
            if let delivery {
                return delivery
            }
            let box = InAppBannerReceiverBox(environment: environment, credential: credential)
            self.box = box
            let controlled = ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-banner-clock")
            let preferences = environment.preferences
            let model = DeliveryModel(
                client: MsgrClient(baseURL: environment.baseURL, credential: credential),
                makeParts: { try box.parts($0) },
                notifier: InAppBannerRecordingNotifier(),
                messagePreviews: { preferences.storedMessagePreviews() },
                storedAppLock: { preferences.stored()?.appLock },
                inAppBanner: InAppBannerModel(clock: controlled ? handClock.clock : .continuous)
            )
            model.localAci = credential.aci
            delivery = model
            startPreparation()
            return model
        }

        /// Called from the probe's `.task`, which SwiftUI cancels whenever it rebuilds the overlay during launch; a
        /// cancelled task cancels URLSession loads (NSURLErrorCancelled), so the relay's warm-up used to fail. The work
        /// runs in an unstructured task the fixture owns, started once; any later probe instance just awaits it.
        func prepare() async {
            startPreparation()
            await preparation?.value
        }

        /// Starts preparation once both the delivery model and its receiver exist. The probe's first `.task` can run
        /// before the shell builds the model, so `makeDelivery` starts it too: whichever comes second wins.
        private func startPreparation() {
            guard preparation == nil, delivery != nil, box != nil else { return }
            preparation = Task { await runPreparation() }
        }

        private func runPreparation() async {
            guard state == "starting", let delivery, let box else { return }
            state = "preparing"
            delivery.foreground()
            do {
                let receiver = try box.receiver()
                let store = try ConversationStore(database: box.environment.database.database())
                try store.insertConversation(NewConversation(
                    id: "banner-dad", kind: .direct, title: "Dad", recipientAci: InAppBannerUITestRelay.dad
                ))
                if ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-banner-previews-off") {
                    try box.environment.preferences.saveMessagePreviews(false)
                }
                // Diagnostic only: names the relay step a stalled preparation is stuck in. Never a readiness signal.
                let stallReport = Task { [weak self] in
                    try await Task.sleep(for: .seconds(8))
                    let diagnostics = await receiver.relay.diagnostics
                    self?.failure = "stalled at \(diagnostics)"
                }
                defer { stallReport.cancel() }
                do {
                    try await receiver.relay.prepare()
                } catch {
                    failure = await "prepare at \(receiver.relay.diagnostics): \(error)"
                    throw error
                }
                state = "ready"
            } catch {
                failure = failure.isEmpty ? "prepare: \(error)" : failure
                state = "failed"
            }
        }

        func send(_ kind: String) async {
            guard state == "ready" || state == "complete", let box else { return }
            state = "sending"
            firstLayout = 0
            ingress = ProcessInfo.processInfo.systemUptime
            do {
                let relay = try box.receiver().relay
                let group = kind == "group" || kind == "mention"
                let body = switch kind {
                case "dad": "Call when you can"
                case "second": "I can bring the draft"
                case "mention": "@rOwAn can you open the lobby?"
                case "group": "Meeting moved to 7:30"
                default: "Are you still up for coffee at 4?"
                }
                try await relay.send(
                    from: kind == "dad" ? InAppBannerUITestRelay.dad : InAppBannerUITestRelay.mara,
                    body: body, group: group
                )
                completed += 1
                state = "complete"
            } catch {
                failure = "send \(kind): \(error)"
                state = "failed"
            }
        }

        /// MSGR-19.5-IOS: Mara reacts to this account's text / photo / file (or to her own last text, `own`) through
        /// the same encrypted relay and production coordinator callback.
        func react(_ target: InAppBannerUITestRelay.ReactionTarget) async {
            guard state == "ready" || state == "complete", let box else { return }
            state = "sending"
            do {
                try await box.receiver().relay.react(from: InAppBannerUITestRelay.mara, to: target)
                // The banner decision is started, never awaited, by the callback; completion waits for it.
                await delivery?.inAppBanner.settled()
                completed += 1
                state = "complete"
            } catch {
                failure = "react \(target.rawValue): \(error)"
                state = "failed"
            }
        }

        func mute(_ group: Bool) {
            guard let box else { return }
            do {
                try MessageStore(database: box.environment.database.database()).setMuted(
                    true, conversationID: group ? "banner-group" : ConversationFixture.conversationID
                )
            } catch { state = "failed" }
        }

        func advance(_ duration: Duration) async {
            handClock.advance(duration)
            await delivery?.inAppBanner.settleExpiredTimer()
            completed += 1
        }

        func recordLayout() {
            guard firstLayout == 0 else { return }
            firstLayout = ProcessInfo.processInfo.systemUptime
        }

        var isRecordingEntry: Bool {
            entryStarted > 0 && entryFrames.isEmpty
        }

        func beginEntry() {
            entryStarted = ProcessInfo.processInfo.systemUptime
            entrySamples = []
            settledEntryFrames = 0
            entryFrames = ""
        }

        /// Display-link samples of the presentation tree, including offscreen/transparent entry frames.
        /// Publish once after three settled frames (or a bounded diagnostic timeout), so Observation updates
        /// cannot drive the animation being measured. No programmed animation duration supplies this signal.
        func recordEntryFrame(y: CGFloat, opacity: Double) {
            guard isRecordingEntry else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - entryStarted
            entrySamples.append(InAppBannerEntryFrame(seconds: elapsed, y: Double(y), opacity: opacity))
            let atRest = abs(y - InAppBannerStyle.Metric.top) <= 0.25 && opacity >= 0.999
            settledEntryFrames = atRest ? settledEntryFrames + 1 : 0
            guard settledEntryFrames >= 3 || elapsed >= 1 else { return }
            if let data = try? JSONEncoder().encode(entrySamples), let json = String(data: data, encoding: .utf8) {
                entryFrames = json
            }
        }

        func recordNotification() {
            notificationAttempts += 1
        }

        func recordAnnouncement(_ text: String) {
            announcement = text
        }

        func recordOpenedConversation(_ id: String) {
            openedConversation = id
        }

        func recordGeometry(_ frames: [String: CGRect]) {
            timerWidth = frames["timer"]?.width ?? -1
            cardWidth = frames["card"]?.width ?? 0
        }

        func heldTouchBegan() {
            guard !advancedWhileHeld,
                  ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-banner-advance-while-held")
            else { return }
            advancedWhileHeld = true
            handClock.advance(.seconds(8))
        }

        func recordHeldFrame(_ screenshot: Data) {
            heldFrames += 1
            heldScreenshot = screenshot.base64EncodedString()
        }

        func contextChanged(callShowing: Bool, minimized: Bool) {
            guard callShowing, ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-banner-during-call") else {
                return
            }
            let phase = minimized ? "minimized" : "full"
            guard callStates.insert(phase).inserted else { return }
            Task { await send("mara") }
        }
    }

    private struct InAppBannerRecordingNotifier: NewMessageNotifying {
        func notify(title _: String, preview _: String?, messageID _: String, silent _: Bool) async -> Bool {
            await UITestInAppBanner.shared.recordNotification()
            return true
        }

        func withdraw(messageID _: String) {}
    }

    private final class InAppBannerReceiverBox: @unchecked Sendable {
        let environment: AppEnvironment
        private let credential: DeviceCredential
        private let lock = NSLock()
        private var value: InAppBannerUITestRelay.Receiver?

        init(environment: AppEnvironment, credential: DeviceCredential) {
            self.environment = environment
            self.credential = credential
        }

        func parts(_ hooks: DeliveryModel.Hooks) throws -> DeliveryModel.Parts {
            lock.lock()
            defer { lock.unlock() }
            let receiver = try value ?? InAppBannerUITestRelay.makeReceiver(
                database: environment.database.database(), keychain: environment.keychain,
                localAci: credential.aci, onNewText: hooks.onNewText, onReaction: hooks.onReaction
            )
            value = receiver
            return DeliveryModel.Parts(coordinator: receiver.coordinator, messages: receiver.messages)
        }

        func receiver() throws -> InAppBannerUITestRelay.Receiver {
            guard let receiver = lock.withLock({ value }) else { throw CancellationError() }
            return receiver
        }
    }

    struct UITestInAppBannerProbe: View {
        private let fixture = UITestInAppBanner.shared

        /// Status texts are 1 pt and never hit-testable; actions are clear 44 pt targets (the `UITestCallProbeView`
        /// pattern). XCUITest could not land a tap on buttons squeezed into a 1 pt-wide, 1 pt-font stack.
        var body: some View {
            VStack(alignment: .trailing, spacing: 0) {
                VStack(spacing: 0) { status }
                    .font(.system(size: 1)).lineLimit(1).frame(width: 1).opacity(0.01).allowsHitTesting(false)
                HStack(alignment: .bottom, spacing: 0) {
                    VStack(spacing: 0) { reactionActions }
                    VStack(spacing: 0) { relayActions }
                    VStack(spacing: 0) { clockActions }
                }
                // Clear of the tab bar and the composer, so no target covers a control the tests tap.
                .padding(.bottom, 120)
            }
            .task { await fixture.prepare() }
        }

        private func action(_ label: String, _ id: String, perform: @escaping () -> Void) -> some View {
            UITestProbeAction(label: label, identifier: id, perform: perform)
        }

        /// `Text(verbatim:)`: a localized interpolation formats a CGFloat as "%lf" ("-1.000000").
        @ViewBuilder
        private var status: some View {
            Text(fixture.state).accessibilityIdentifier("banner-relay-state")
            Text(fixture.failure).accessibilityIdentifier("banner-relay-failure")
            Text(verbatim: "\(fixture.completed)").accessibilityIdentifier("banner-relay-completed")
            Text(verbatim: "\(fixture.notificationAttempts)").accessibilityIdentifier("banner-notification-attempts")
            Text(verbatim: "\(fixture.firstLayout - fixture.ingress)").accessibilityIdentifier("banner-layout-latency")
            Text(verbatim: "\(fixture.heldFrames)").accessibilityIdentifier("banner-held-frames")
            Text(verbatim: "\(fixture.timerWidth)").accessibilityIdentifier("banner-timer-width")
            Text(verbatim: "\(fixture.cardWidth)").accessibilityIdentifier("banner-card-width")
            Text(fixture.announcement).accessibilityIdentifier("banner-announcement")
            Text(NotificationRoute.shared.pendingMessageID ?? fixture.openedConversation)
                .accessibilityIdentifier("banner-route")
            Text("Held screenshot").accessibilityValue(fixture.heldScreenshot)
                .accessibilityIdentifier("banner-held-screenshot")
            Text(fixture.entryFrames.isEmpty ? "recording" : "complete")
                .accessibilityValue(fixture.entryFrames).accessibilityIdentifier("banner-entry-frames")
        }

        @ViewBuilder
        private var relayActions: some View {
            ForEach(["mara", "second", "dad", "group", "mention"], id: \.self) { kind in
                action(kind, "banner-relay-\(kind)") { Task { await fixture.send(kind) } }
            }
            action("Mute direct", "banner-mute-direct") { fixture.mute(false) }
        }

        /// MSGR-19.5-IOS: Mara's reactions (InAppBannerReactionUITests).
        private var reactionActions: some View {
            ForEach(["comment", "photo", "file", "own"], id: \.self) { kind in
                action("React \(kind)", "banner-react-\(kind)") {
                    guard let target = InAppBannerUITestRelay.ReactionTarget(rawValue: kind) else { return }
                    Task { await fixture.react(target) }
                }
            }
        }

        @ViewBuilder
        private var clockActions: some View {
            action("Mute group", "banner-mute-group") { fixture.mute(true) }
            action("Advance 3.999", "banner-clock-3999") { Task { await fixture.advance(.milliseconds(3999)) } }
            action("Advance 0.001", "banner-clock-1") { Task { await fixture.advance(.milliseconds(1)) } }
            action("Advance 4", "banner-clock-4000") { Task { await fixture.advance(.seconds(4)) } }
            action("Advance 2", "banner-clock-2000") { Task { await fixture.advance(.seconds(2)) } }
        }
    }

#endif

extension View {
    /// The same fixture's completion probe remains reachable while a call covers the shell.
    @ViewBuilder
    func uiTestInAppBannerProbe() -> some View {
        #if DEBUG
            if UITestInAppBanner.isRequested {
                overlay(alignment: .bottomTrailing) { UITestInAppBannerProbe() }
            } else {
                self
            }
        #else
            self
        #endif
    }
}
