import Foundation
import MsgrStorage
import Observation

/// Scene visibility is separate from delivery's socket lifecycle. Retained navigation stacks are not visibility.
struct InAppBannerContext: Equatable, Sendable {
    var active = false
    var tabsVisible = false
    var requiresAuthentication = true
    var callShowing = false
    var visibleConversationID: String?

    var allowsPresentation: Bool {
        active && tabsVisible && !requiresAuthentication && !callShowing
    }
}

/// Injectable monotonic clock and cancellable sleeper, shared by expiration and the rendered progress line.
struct InAppBannerClock: Sendable {
    var now: @Sendable () -> Duration
    /// Sleeps UNTIL an absolute monotonic deadline, so registering after a clock advance cannot extend a lifetime.
    var sleep: @Sendable (Duration) async throws -> Void

    static let continuous: Self = {
        let clock = ContinuousClock()
        let origin = clock.now
        return Self(
            now: { origin.duration(to: clock.now) },
            sleep: { try await clock.sleep(until: origin.advanced(by: $0)) }
        )
    }()
}

/// One presentation slot, ordered metadata reads and generation-scoped expiration. Suppressed events never replay.
@MainActor
@Observable
final class InAppBannerModel {
    static let lifetime: Duration = .seconds(4)
    private(set) var current: InAppBannerPresentation?
    private(set) var context = InAppBannerContext()
    private(set) var generation: UInt64 = 0
    private(set) var isHeld = false
    @ObservationIgnored private let clock: InAppBannerClock
    @ObservationIgnored private var deadline: Duration?
    @ObservationIgnored private var remaining = InAppBannerModel.lifetime
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private var seen: [String] = []

    init(clock: InAppBannerClock = .continuous) {
        self.clock = clock
    }

    deinit {
        timer?.cancel()
    }

    func updateContext(_ context: InAppBannerContext) {
        guard self.context != context else { return }
        self.context = context
        revision &+= 1
        if !context.allowsPresentation || current?.conversationID == context.visibleConversationID {
            dismiss()
        }
    }

    /// A privacy change invalidates both visible and suspended content, including an OFF→ON round trip.
    func invalidateContent() {
        revision &+= 1
        dismiss()
    }

    /// Starts the event's lookup and presentation decision WITHOUT awaiting it: `DeliveryModel.newText` runs inside
    /// `DeliveryCoordinator.process`, which awaits it before acking, so the banner must never hold the ack. Events are
    /// chained here on the main actor, in call order; `settled()` waits for every decision started so far.
    /// MSGR-19.5-IOS: `eventID` (default: the message id) is what is shown at most once, so two reactions to one
    /// message are two events while the banner still routes by `messageID`.
    func receive(
        messageID: String,
        eventID: String? = nil,
        lookup: @escaping @Sendable () async -> (InAppBannerMessage?, Bool),
        revalidate: @escaping @MainActor () -> InAppBannerContext
    ) {
        let eventID = eventID ?? messageID
        let revision = revision
        guard context.allowsPresentation else { return }
        let previous = queue
        let work = Task { [weak self] in
            await previous?.value
            guard let self, revision == self.revision else { return }
            let (message, previewsOn) = await lookup()
            updateContext(revalidate())
            guard revision == self.revision, context.allowsPresentation, let message,
                  message.messageID == messageID, !message.extensionNotified,
                  message.conversationID != context.visibleConversationID,
                  !message.isMuted || (message.isGroup && message.mentionsSelf),
                  !seen.contains(eventID)
            else { return }
            seen.append(eventID)
            if seen.count > 256 {
                seen.removeFirst()
            }
            present(message, previewsOn: previewsOn)
        }
        queue = work
    }

    /// Waits until every event started so far finished its lookup and decision (tests wait on it, never a sleep).
    func settled() async {
        await queue?.value
    }

    private func present(_ message: InAppBannerMessage, previewsOn: Bool) {
        expireIfNeeded()
        // MSGR-19.5-IOS: a reaction is never counted as a new message, nor counts one shown before it.
        let sameConversation = current?.conversationID == message.conversationID && current?.isReaction == false
        let count = !message.isReaction && sameConversation ? (current?.count ?? 0) + 1 : 1
        current = InAppBannerPresenter.presentation(message, count: count, previewsOn: previewsOn)
        remaining = Self.lifetime
        generation &+= 1
        arm()
    }

    func dismiss() {
        timer?.cancel()
        timer = nil
        deadline = nil
        current = nil
        isHeld = false
        generation &+= 1
    }

    func open(using route: NotificationRoute = .shared) {
        guard context.allowsPresentation, let current else {
            dismiss()
            return
        }
        route.receive(messageID: current.messageID)
        dismiss()
    }

    func setHeld(_ held: Bool) {
        guard current != nil, held != isHeld else { return }
        if held {
            remaining = max(.zero, (deadline ?? clock.now()) - clock.now())
            timer?.cancel()
            deadline = nil
            isHeld = true
        } else {
            isHeld = false
            arm()
        }
    }

    var progress: Double {
        let left = isHeld ? remaining : max(.zero, (deadline ?? clock.now()) - clock.now())
        return min(1, max(0, Self.seconds(left) / Self.seconds(Self.lifetime)))
    }

    /// Completion handle for deterministic tests of cancellation and obsolete deadlines.
    var pendingExpiration: Task<Void, Never>? {
        timer
    }

    /// Also called after a controlled clock advance; expiration never depends on a render tick.
    func expireIfNeeded() {
        if !isHeld, let deadline, clock.now() >= deadline {
            dismiss()
        }
    }

    /// A controlled-clock caller can await the actual timer completion after advancing to its deadline.
    func settleExpiredTimer() async {
        guard !isHeld, let deadline, clock.now() >= deadline else { return }
        await timer?.value
    }

    private func arm() {
        timer?.cancel()
        guard !isHeld else { return }
        let deadline = clock.now() + remaining
        self.deadline = deadline
        let generation = generation
        let sleep = clock.sleep
        timer = Task { [weak self] in
            do {
                try await sleep(deadline)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            expireIfNeeded()
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
