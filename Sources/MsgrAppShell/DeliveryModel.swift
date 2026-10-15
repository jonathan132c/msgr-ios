import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrProtocol
import MsgrStorage
import Observation

/// Posts the local "new message" notification. The live one is `LocalMessageNotifier` (iOS only); macOS builds get
/// none. Implementations receive only a display title — never a body, an aci or a number.
protocol NewMessageNotifying: Sendable {
    /// Asks for alert / sound permission (once per process is enough; repeats are no-ops for the system).
    func requestAuthorization() async
    /// Shows "New message" under `title`.
    func notify(title: String) async
}

/// Live delivery from the shell (MSGR-4.7-IOS): owns the registered device's `DeliveryCoordinator` — the websocket
/// while the app is in the foreground, the `GET /messages` pull path on every connect and on a background push — and
/// the APNs token's registration.
///
/// Invariants:
/// - The coordinator is built lazily on the first trigger over the ONE shared database (`LaunchDatabase`); a failure
///   to open is retried on the next trigger. A DEBUG UI-test launch builds no `DeliveryModel` at all (no network).
/// - 4409 (another connection for this device) is terminal for the process: `state` becomes `.signedInElsewhere` and
///   nothing reconnects.
/// - A new text posts a local notification only while the app is not active (checked again after the title lookup,
///   which reads the database off the main actor); the notification carries the conversation's title (or "Unknown")
///   and the literal "New message" — never the body. During a push wake a conversation title is notified at most once
///   (`NewMessageCoalescer`), so a backlog drain does not post one banner per stored text.
/// - A push wake's drain is time-limited (`pushDrainBudget`) and `stopPushDrain` (background-task expiry) ends it
///   early; either way what was stored is reported and the rest stays queued for the next drain.
/// - An incoming attachment message is a new message like a text ("New message" only); its files are downloaded by
///   `AttachmentDownloader` only after the envelope was acked — after a socket frame's ack frame was sent
///   (`onAttachmentAcked`) and after every drain — never inside the envelope's transaction, so the ack-after-commit
///   contract is unchanged, and never for a text. At most one pass runs at a time (`DownloadPassCoalescer`); a
///   request meanwhile is one more pass after it (MSGR-5.5-IOS).
/// - The push token is sent hex-encoded with `PUT /accounts/push` and never logged; `signOut` deletes it
///   (best-effort) and stops the coordinator. Nothing here logs.
@Observable
@MainActor
final class DeliveryModel {
    enum State: Equatable {
        /// Connected, connecting or backing off; nothing to show.
        case live
        /// The server closed with 4409: this account is connected on another device. Shown as a banner.
        case signedInElsewhere
    }

    /// What `makeCoordinator` built.
    struct Parts: Sendable {
        let coordinator: DeliveryCoordinator
        let messages: MessageStore
        /// Fetches incoming attachments AFTER their envelopes were acked (MSGR-5.5-IOS); nil in tests that need none.
        var downloader: AttachmentDownloader?

        init(coordinator: DeliveryCoordinator, messages: MessageStore, downloader: AttachmentDownloader? = nil) {
            self.coordinator = coordinator
            self.messages = messages
            self.downloader = downloader
        }
    }

    /// The coordinator's callbacks, routed back to the model.
    struct Hooks: Sendable {
        let afterDrain: @Sendable () async -> Void
        let onNewText: @Sendable (String) async -> Void
        let onReplaced: @Sendable () async -> Void
        /// A socket frame's attachment message was acked: its files may be downloaded.
        let onAttachmentAcked: @Sendable () async -> Void
    }

    private(set) var state: State = .live

    /// The prekey lifecycle a drain hands rotation to (one `PreKeyManager` at a time); nil on a background launch.
    @ObservationIgnored weak var preKeySetup: PreKeySetupModel?
    /// The disappearing-message job every drained batch sweeps (MSGR-5.3-IOS); nil on a background launch.
    @ObservationIgnored weak var expiryJob: ExpiryJob?

    @ObservationIgnored private let client: MsgrClient
    @ObservationIgnored private let makeParts: @Sendable (Hooks) throws -> Parts
    @ObservationIgnored private let notifier: (any NewMessageNotifying)?
    @ObservationIgnored private let registerForPush: @MainActor () -> Void
    @ObservationIgnored private var parts: Parts?
    /// Live delivery's download passes, one at a time; nil until `parts` has a downloader.
    @ObservationIgnored private var downloads: DownloadPassCoalescer?
    @ObservationIgnored private var isAppActive = false
    @ObservationIgnored private var askedForNotifications = false
    @ObservationIgnored private var coalescer = NewMessageCoalescer()

    /// How long a push wake's drain may run: headroom inside the ~30 s iOS gives a content-available wake.
    static let pushDrainBudget: Duration = .seconds(20)

    /// `client` carries the device credential (push token routes); `makeParts` opens the database and builds the
    /// coordinator; `registerForPush` asks the system for an APNs token (UIKit only).
    init(
        client: MsgrClient,
        makeParts: @escaping @Sendable (Hooks) throws -> Parts,
        notifier: (any NewMessageNotifying)?,
        registerForPush: @escaping @MainActor () -> Void = {}
    ) {
        self.client = client
        self.makeParts = makeParts
        self.notifier = notifier
        self.registerForPush = registerForPush
    }

    // MARK: - Lifecycle

    /// The app became active: connect (cancelling a pending background disconnect), and on the first call ask for
    /// notification permission and an APNs token.
    func foreground() {
        isAppActive = true
        if !askedForNotifications {
            askedForNotifications = true
            registerForPush()
            if let notifier {
                Task { await notifier.requestAuthorization() }
            }
        }
        guard state == .live, let coordinator = resolve()?.coordinator else { return }
        Task { await coordinator.enterForeground() }
    }

    /// The app entered the background: the socket closes after the 10 s grace.
    func background() {
        isAppActive = false
        guard let coordinator = parts?.coordinator else { return }
        Task { await coordinator.enterBackground() }
    }

    /// A content-available push arrived: run the pull path for at most `pushDrainBudget`, notifying each conversation
    /// at most once. True when it stored at least one new text.
    func handlePush() async throws -> Bool {
        guard let coordinator = resolve()?.coordinator else { throw DeliveryFailure.storage }
        coalescer.beginWake()
        defer { coalescer.endWake() }
        return try await !coordinator.drain(budget: Self.pushDrainBudget).newTexts.isEmpty
    }

    /// The push wake's background time expired: end its drain at the next envelope boundary.
    func stopPushDrain() {
        guard let coordinator = parts?.coordinator else { return }
        Task { await coordinator.stopDrain() }
    }

    /// Registers the APNs `token` with the server (`PUT /accounts/push`, idempotent); called on every launch and token
    /// change. A failure is retried by the next launch.
    func registerPushToken(_ token: Data) {
        let request = PushTokenRequest(token: token.map { String(format: "%02x", $0) }.joined())
        let client = client
        Task { try? await client.setPushToken(request) }
    }

    /// Signing out (re-registering): unregister the push token (best-effort) and stop delivery for good.
    func signOut() async {
        try? await client.clearPushToken()
        await parts?.coordinator.disconnect()
        parts = nil
        if DeliveryHub.current === self {
            DeliveryHub.current = nil
        }
    }

    // MARK: - Coordinator callbacks

    private func resolve() -> Parts? {
        if let parts {
            return parts
        }
        let hooks = Hooks(
            afterDrain: { [weak self] in await self?.drained() },
            onNewText: { [weak self] messageID in await self?.newText(messageID: messageID) },
            onReplaced: { [weak self] in await self?.replaced() },
            onAttachmentAcked: { [weak self] in await self?.downloadAttachments() }
        )
        parts = try? makeParts(hooks)
        if let downloader = parts?.downloader {
            downloads = DownloadPassCoalescer { _ = await downloader.downloadPending() }
        }
        return parts
    }

    private func drained() {
        preKeySetup?.rotateIfNeeded()
        downloadAttachments()
        expiryJob?.sweep()
    }

    /// Asks for a download pass over every pending incoming file (a no-op when there is none), coalesced with the one
    /// already running.
    private func downloadAttachments() {
        downloads?.request()
    }

    private func replaced() {
        state = .signedInElsewhere
    }

    private func newText(messageID: String) async {
        guard !isAppActive, let notifier, let messages = parts?.messages else { return }
        let title = await Self.notificationTitle(messageID: messageID) {
            try? messages.notificationTitle(messageID: $0)
        }
        // The lookup suspended: the app may have become active meanwhile.
        guard !isAppActive, coalescer.admits(title) else { return }
        await notifier.notify(title: title)
    }

    /// The notification title for `messageID` ("Unknown" when untitled), looked up OFF the main actor: `lookup` is a
    /// synchronous database read that can wait behind an envelope's write.
    nonisolated static func notificationTitle(
        messageID: String,
        lookup: @escaping @Sendable (String) -> String?
    ) async -> String {
        await Task.detached { ConversationPresenter.name(lookup(messageID)) }.value
    }
}

/// The process's one `DeliveryModel`, reachable from the app delegate as well as `ShellView`: a content-available push
/// can launch the app in the background before any scene exists, so the delegate builds it from the stored credential.
@MainActor
enum DeliveryHub {
    static var current: DeliveryModel?

    /// The current model, or one built from `CredentialStore.launchState()` when the device is registered; nil when it
    /// is not (or in a UI-test launch).
    static func resolve() -> DeliveryModel? {
        if let current {
            return current
        }
        let environment = AppEnvironment.launch
        guard case let .registered(credential) = environment.credentialStore.launchState() else { return nil }
        return environment.makeDelivery(credential: credential, preKeySetup: nil)
    }
}
