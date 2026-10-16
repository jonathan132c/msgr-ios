import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrProtocol
import MsgrSettingsFeature
import MsgrStorage
import Observation

/// Posts the local "new message" notification. The live one is `LocalMessageNotifier` (iOS only); macOS builds get
/// none. Implementations receive a display title and an opaque local message id — never a body, aci or number.
protocol NewMessageNotifying: Sendable {
    /// Shows "New message" under `title`.
    func notify(title: String, messageID: String) async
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
/// - MSGR-2.9-IOS: a transient token-upload failure (offline, 5xx, 408, 429) is retried with a bounded backoff (1 s,
///   2 s, 4 s, 8 s: at most `pushTokenAttempts` tries), and a token the server has not confirmed is sent again on the
///   next foreground. The first foreground asks for notification permission only while it is `.notDetermined` — an
///   upgraded account's earlier choice is never re-requested — and the user-invoked Notifications screen covers the
///   rest. Each foreground also runs the profile lifecycle (owed and stale peer fetches, the own profile's owed
///   upload, the unsynced "Who can find me by number"). A new text whose conversation is still untitled waits at most
///   `profileWaitBudget` for the peer's profile before the notification is posted, so its title is the name when it
///   can be.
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
    @ObservationIgnored private let authorizer: (any NotificationAuthorizing)?
    @ObservationIgnored private let registerForPush: @MainActor () -> Void
    @ObservationIgnored private let sleep: UploadBackoff.Sleeper
    @ObservationIgnored private var parts: Parts?
    /// Live delivery's download passes, one at a time; nil until `parts` has a downloader.
    @ObservationIgnored private var downloads: DownloadPassCoalescer?
    @ObservationIgnored private var isAppActive = false
    @ObservationIgnored private var askedForNotifications = false
    @ObservationIgnored private var coalescer = NewMessageCoalescer()
    /// The latest APNs token and whether the server confirmed it (re-sent on foreground until it has).
    @ObservationIgnored private var pushToken: Data?
    @ObservationIgnored private var confirmedPushToken: Data?
    @ObservationIgnored private var pushUpload: Task<Bool, Never>?
    @ObservationIgnored private var profileLifecycle: Task<Void, Never>?
    /// The first foreground's permission check, for callers that must wait for it.
    @ObservationIgnored private(set) var permissionCheck: Task<Void, Never>?

    /// How long a push wake's drain may run: headroom inside the ~30 s iOS gives a content-available wake.
    static let pushDrainBudget: Duration = .seconds(20)
    /// How many times one token upload is tried before waiting for the next foreground.
    static let pushTokenAttempts = 5
    /// The longest a new-text notification waits for the peer's profile (inside the push wake's budget).
    static let profileWaitBudget: Duration = .seconds(2)

    /// `client` carries the device credential (push token routes); `makeParts` opens the database and builds the
    /// coordinator; `authorizer` reads and requests notification permission; `registerForPush` asks the system for an
    /// APNs token (UIKit only); `sleep` paces the token retry (tests inject one).
    init(
        client: MsgrClient,
        makeParts: @escaping @Sendable (Hooks) throws -> Parts,
        notifier: (any NewMessageNotifying)?,
        authorizer: (any NotificationAuthorizing)? = nil,
        registerForPush: @escaping @MainActor () -> Void = {},
        sleep: @escaping UploadBackoff.Sleeper = UploadBackoff.taskSleep
    ) {
        self.client = client
        self.makeParts = makeParts
        self.notifier = notifier
        self.authorizer = authorizer
        self.registerForPush = registerForPush
        self.sleep = sleep
    }

    // MARK: - Lifecycle

    /// The app became active: connect (cancelling a pending background disconnect); on the first call register for an
    /// APNs token and ask for notification permission if it was never decided; re-send an unconfirmed push token; run
    /// the profile lifecycle.
    func foreground() {
        isAppActive = true
        if !askedForNotifications {
            askedForNotifications = true
            registerForPush()
            if let authorizer {
                permissionCheck = Task { await Self.requestIfUndetermined(authorizer) }
            }
        }
        if let pushToken, pushToken != confirmedPushToken, pushUpload == nil {
            registerPushToken(pushToken)
        }
        guard state == .live, let parts = resolve() else { return }
        let coordinator = parts.coordinator
        Task { await coordinator.enterForeground() }
        if let profiles = parts.profiles {
            profileLifecycle = Task { await Self.runProfileLifecycle(profiles) }
        }
    }

    /// The last foreground's profile work, for callers that must wait for it.
    var pendingProfileLifecycle: Task<Void, Never>? {
        profileLifecycle
    }

    /// The first-foreground permission request: only while undetermined, so a decided choice (an upgraded build-8
    /// account's included) is never re-requested.
    nonisolated static func requestIfUndetermined(_ authorizer: any NotificationAuthorizing) async {
        guard await authorizer.status() == .notDetermined else { return }
        _ = await authorizer.requestAlertSound()
    }

    /// One foreground's profile work: owed and stale peer fetches, the own profile's owed upload, discoverability.
    nonisolated static func runProfileLifecycle(_ profiles: ProfileHub.Parts) async {
        await profiles.refresher.refreshPending()
        await profiles.refresher.refreshStale(olderThan: ProfileHub.staleAfter)
        _ = try? await profiles.manager.uploadIfNeeded()
        await profiles.discoverability.syncIfNeeded()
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
    /// change. Transient failures are retried (`uploadPushToken`); a token still unconfirmed is sent again on the next
    /// foreground.
    @discardableResult
    func registerPushToken(_ token: Data) -> Task<Bool, Never> {
        pushToken = token
        pushUpload?.cancel()
        let upload = Task { [weak self] in
            guard let self else { return false }
            let confirmed = await uploadPushToken(token)
            pushUpload = nil
            return confirmed
        }
        pushUpload = upload
        return upload
    }

    /// The token upload in flight (a foreground re-send included), for callers that must wait for it.
    var pendingPushUpload: Task<Bool, Never>? {
        pushUpload
    }

    /// `PUT /accounts/push` for `token`, retried on a transient failure up to `pushTokenAttempts` times with the
    /// `UploadBackoff` delays; true once the server confirmed it. A permanent refusal (401, 4xx) or a cancelled wait
    /// stops at once. The token is never logged, and no error carries it.
    @discardableResult
    func uploadPushToken(_ token: Data) async -> Bool {
        let request = PushTokenRequest(token: token.map { String(format: "%02x", $0) }.joined())
        for attempt in 1 ... Self.pushTokenAttempts {
            do {
                try await client.setPushToken(request)
                if pushToken == nil || pushToken == token {
                    confirmedPushToken = token
                }
                return true
            } catch where Self.isTransient(error) && attempt < Self.pushTokenAttempts {
                do {
                    try await sleep(UploadBackoff.delay(afterFailures: attempt))
                } catch {
                    return false
                }
            } catch {
                return false
            }
        }
        return false
    }

    /// Worth retrying: no response, a missing credential, 408, 429 or any 5xx.
    nonisolated static func isTransient(_ error: MsgrAPIError) -> Bool {
        switch error {
        case .transport, .rateLimited: true
        case let .http(status, _): status == 408 || status >= 500
        default: false
        }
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

    /// A text was stored (the coordinator's `onNewText`): post its local notification when the app is not active.
    func newText(messageID: String) async {
        guard !isAppActive, let notifier, let parts else { return }
        let messages = parts.messages
        let lookup: @Sendable (String) -> String? = { try? messages.notificationTitle(messageID: $0) }
        var title = await Self.notificationTitle(messageID: messageID, lookup: lookup)
        if title == ConversationPresenter.name(nil), let refresher = parts.profiles?.refresher {
            // Untitled: the text may just have shared the sender's key. Give the profile fetch a bounded moment.
            await Self.waitBriefly(Self.profileWaitBudget, sleep: sleep) { await refresher.refreshPending() }
            title = await Self.notificationTitle(messageID: messageID, lookup: lookup)
        }
        // The lookup suspended: the app may have become active meanwhile.
        guard !isAppActive, coalescer.admits(title) else { return }
        await notifier.notify(title: title, messageID: messageID)
    }

    /// Runs `work` on its own task and waits for it at most `budget`: whichever finishes first — the work or the
    /// budget — ends the wait. The work itself is never cancelled by the wait running out (a cancelled fetch would be
    /// recorded as a failure), and the wait never outlasts the budget (a task group would, since it waits for every
    /// child, and awaiting a task's value is not cancellable).
    nonisolated static func waitBriefly(
        _ budget: Duration,
        sleep: @escaping UploadBackoff.Sleeper,
        _ work: @escaping @Sendable () async -> Void
    ) async {
        let running = Task { await work() }
        let first = FirstFinisher()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            first.arm(continuation)
            Task {
                await running.value
                first.finish()
            }
            let timer = Task {
                try? await sleep(budget)
                first.finish()
            }
            first.onFinish { timer.cancel() }
        }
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
        guard case let .registered(credential) = environment.launchState() else { return nil }
        return environment.makeDelivery(credential: credential, preKeySetup: nil)
    }
}

/// Resumes one continuation exactly once, for whichever of several racers finishes first.
private final class FirstFinisher: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false
    private var cleanup: (@Sendable () -> Void)?

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    /// Runs `body` once the race is decided (at once if it already is).
    func onFinish(_ body: @escaping @Sendable () -> Void) {
        let runNow = lock.withLock {
            guard !finished else { return true }
            cleanup = body
            return false
        }
        if runNow {
            body()
        }
    }

    func finish() {
        let (resume, cleanup) = lock.withLock { () -> (CheckedContinuation<Void, Never>?, (@Sendable () -> Void)?) in
            guard !finished else { return (nil, nil) }
            finished = true
            defer {
                continuation = nil
                self.cleanup = nil
            }
            return (continuation, self.cleanup)
        }
        resume?.resume()
        cleanup?()
    }
}
