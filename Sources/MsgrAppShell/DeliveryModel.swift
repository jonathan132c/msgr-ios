import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage
import Observation

/// Posts the local "new message" notification. The live one is `LocalMessageNotifier` (iOS only); macOS builds get
/// none. Implementations receive a display title, the text only when `DeliveryModel` allowed a preview (MSGR-4.10-IOS;
/// no default, so each must decide) and an opaque local message id — never an aci or a number.
protocol NewMessageNotifying: Sendable {
    /// Shows `preview` — or "New message" when it is nil — under `title`, routing a tap by `messageID`. `silent`
    /// posts it without a sound: a later banner of an alert push whose first banner already sounded (MSGR-4.24-IOS).
    func notify(title: String, preview: String?, messageID: String, silent: Bool) async
}

/// Live delivery from the shell (MSGR-4.7-IOS): owns the registered device's `DeliveryCoordinator` — the websocket
/// while the app is in the foreground, the `GET /messages` pull path on every connect and on a background push — and
/// the APNs token's registration.
///
/// Invariants:
/// - The coordinator is built lazily on the first trigger over the ONE shared database (`LaunchDatabase`); a failure
///   to open is retried on the next trigger. Ordinary DEBUG UI-test launches build no delivery; the explicit
///   foreground-banner fixture substitutes transport and uses this same model and coordinator.
/// - 4409 (another connection for this device) is terminal for the process: `state` becomes `.signedInElsewhere` and
///   nothing reconnects.
/// - MSGR-20.8-IOS: while the app is active an eligible new message plays the in-app incoming cue (`MessageSounding`,
///   at most once per second; DeliveryModel+Sounds.swift) — never a local notification; MSGR-19.2-IOS shows the
///   in-app banner (`inAppBanner`, DeliveryModel+InAppBanner.swift) beside it.
/// - A new text posts a local notification only while the app is not active (checked again after the title lookup,
///   which reads the database off the main actor); the notification carries the conversation's title (or "Unknown")
///   and, as its body, the literal "New message" unless a preview is allowed. During a push wake a conversation title
///   is notified at most once (`NewMessageCoalescer`), so a backlog drain does not post one banner per stored text.
/// - MSGR-4.10-IOS: the body is the locally decrypted text ONLY while "Show message text" is on and the app lock does
///   not require authentication, decided at post time and failing CLOSED (DeliveryModel+Preview.swift).
/// - MSGR-4.20/4.24-IOS: an alert push's drain (`handlePush(presentedRemotely: true)`) posts each stored message's
///   banner (also an Undecryptable / Unsupported row's) as its ONE notification; the extension, finding those envelopes
///   stored, completes the push with no alert and no sound, so the wake's first banner sounds. What this drain never
///   notifies (not yet fetched, a locked first contact) keeps the relay's alert, which the extension shows on failure.
/// - MSGR-4.21-IOS: a message the Notification Service Extension already announced (`extension_notified`) gets no
///   banner here; each foreground re-fetches every live observation, since the extension writes from another process.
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
/// - MSGR-8.5-IOS: the PushKit VoIP token goes to the same `PUT /accounts/push` with `platform: "apns-voip"`, with the
///   same bounded retry and foreground re-send (DeliveryModel+VoIP.swift), and is never logged either. A VoIP push's
///   pull is `handlePush`, driven by `CallKitBridge` after it reported the call to CallKit.
@Observable
@MainActor
final class DeliveryModel {
    enum State: Equatable {
        /// Connected, connecting or backing off; nothing to show.
        case live
        /// The server closed with 4409: this account is connected on another device. Shown as a banner.
        case signedInElsewhere
    }

    private(set) var state: State = .live
    /// One foreground slot, independent of whether a local notification sink exists on this platform.
    let inAppBanner: InAppBannerModel
    @ObservationIgnored weak var calls: CallPresentation?
    @ObservationIgnored var localAci = ""

    /// The prekey lifecycle a drain hands rotation to (one `PreKeyManager` at a time); nil on a background launch.
    @ObservationIgnored weak var preKeySetup: PreKeySetupModel?
    /// The disappearing-message job every drained batch sweeps (MSGR-5.3-IOS); nil on a background launch.
    @ObservationIgnored weak var expiryJob: ExpiryJob?
    /// The shell's app lock (MSGR-4.10-IOS: a preview is hidden while it requires authentication); nil on a background
    /// launch, where `storedAppLock` decides.
    @ObservationIgnored weak var appLock: AppLockController?

    @ObservationIgnored private let client: MsgrClient
    @ObservationIgnored let messagePreviews: @Sendable () -> Bool?
    @ObservationIgnored let storedAppLock: @Sendable () -> Bool?
    @ObservationIgnored private let makeParts: @Sendable (Hooks) throws -> Parts
    @ObservationIgnored private let notifier: (any NewMessageNotifying)?
    @ObservationIgnored private let authorizer: (any NotificationAuthorizing)?
    @ObservationIgnored private let registerForPush: @MainActor () -> Void
    @ObservationIgnored private let sleep: UploadBackoff.Sleeper
    @ObservationIgnored private(set) var parts: Parts?
    /// Live delivery's download passes, one at a time; nil until `parts` has a downloader.
    @ObservationIgnored private var downloads: DownloadPassCoalescer?
    @ObservationIgnored private(set) var isAppActive = false
    /// MSGR-20.8-IOS: the in-app incoming cue's player, application state and coalescing (DeliveryModel+Sounds.swift).
    @ObservationIgnored let soundCue: IncomingSoundCue
    /// A foreground visit can change privacy settings while a notification lookup is suspended.
    @ObservationIgnored private var foregroundRevision: UInt64 = 0
    @ObservationIgnored private var askedForNotifications = false
    @ObservationIgnored private var coalescer = NewMessageCoalescer()
    /// Alert drains in flight (MSGR-4.20/4.24-IOS): the extension completes their push silently once the app stored
    /// its message, so only the first banner of the wake sounds.
    @ObservationIgnored private var remoteAlertDrains = 0
    /// The latest APNs token and whether the server confirmed it (re-sent on foreground until it has).
    @ObservationIgnored private var pushToken: Data?
    @ObservationIgnored private var confirmedPushToken: Data?
    @ObservationIgnored private var pushUpload: Task<Bool, Never>?
    /// MSGR-8.5-IOS: the latest PushKit VoIP token, whether the server confirmed it, and its upload in flight
    /// (DeliveryModel+VoIP.swift) — the same retry and foreground re-send as the APNs token, on its own platform.
    @ObservationIgnored var voipToken: Data?
    @ObservationIgnored var confirmedVoIPToken: Data?
    @ObservationIgnored var voipUpload: Task<Bool, Never>?
    @ObservationIgnored private var profileLifecycle: Task<Void, Never>?
    /// The first foreground's permission check, for callers that must wait for it.
    @ObservationIgnored private(set) var permissionCheck: Task<Void, Never>?
    /// The last foreground's re-read of what another process stored (MSGR-4.21-IOS), for callers that must wait for it.
    @ObservationIgnored private(set) var externalRefresh: Task<Void, Never>?

    /// How long a push wake's drain may run: headroom inside the ~30 s iOS gives a content-available wake.
    static let pushDrainBudget: Duration = .seconds(20)
    /// How many times one token upload is tried before waiting for the next foreground.
    static let pushTokenAttempts = 5
    /// The longest a new-text notification waits for the peer's profile (inside the push wake's budget).
    static let profileWaitBudget: Duration = .seconds(2)

    /// `client` carries the device credential (push token routes); `makeParts` opens the database and builds the
    /// coordinator; `authorizer` reads and requests notification permission; `registerForPush` asks the system for an
    /// APNs token (UIKit only); `sleep` paces the token retry (tests inject one). `messagePreviews` / `storedAppLock`
    /// read the stored settings off the main actor, nil when unreadable (the defaults: never a preview, MSGR-4.10-IOS).
    /// MSGR-20.8-IOS: `sounds` plays the in-app incoming cue (none: silent); `applicationIsActive` reads the
    /// application's state (`UIApplication.shared.applicationState == .active`); `soundClock` paces its coalescing.
    init(
        client: MsgrClient,
        makeParts: @escaping @Sendable (Hooks) throws -> Parts,
        notifier: (any NewMessageNotifying)?,
        authorizer: (any NotificationAuthorizing)? = nil,
        registerForPush: @escaping @MainActor () -> Void = {},
        sleep: @escaping UploadBackoff.Sleeper = UploadBackoff.taskSleep,
        messagePreviews: @escaping @Sendable () -> Bool? = { nil },
        storedAppLock: @escaping @Sendable () -> Bool? = { nil },
        sounds: (any MessageSounding)? = nil,
        applicationIsActive: @escaping @MainActor () -> Bool = IncomingSoundCue.liveApplicationIsActive,
        soundClock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        inAppBanner: InAppBannerModel? = nil
    ) {
        self.client = client
        self.makeParts = makeParts
        self.notifier = notifier
        self.authorizer = authorizer
        self.registerForPush = registerForPush
        self.sleep = sleep
        self.messagePreviews = messagePreviews
        self.storedAppLock = storedAppLock
        soundCue = IncomingSoundCue(sounds: sounds, applicationIsActive: applicationIsActive, clock: soundClock)
        self.inAppBanner = inAppBanner ?? InAppBannerModel()
    }

    // MARK: - Lifecycle

    /// The app became active: connect (cancelling a pending background disconnect); on the first call register for an
    /// APNs token and ask for notification permission if it was never decided; re-send an unconfirmed push token; run
    /// the profile lifecycle.
    func foreground() {
        foregroundRevision &+= 1
        isAppActive = true
        sceneActivity(true)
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
        resendUnconfirmedVoIPToken()
        guard state == .live, let parts = resolve() else { return }
        let coordinator = parts.coordinator
        // MSGR-4.21-IOS: the extension may have stored messages while the app was away; GRDB sees only this process's
        // writes, so every live observation (the chat list, an open conversation) is told to fetch again.
        let messages = parts.messages
        externalRefresh = Task.detached { try? messages.notifyExternalChanges() }
        Task { await coordinator.enterForeground() }
        if let profiles = parts.profiles {
            profileLifecycle = Task { await Self.runProfileLifecycle(profiles) }
        }
    }

    /// The last foreground's profile work, for callers that must wait for it.
    var pendingProfileLifecycle: Task<Void, Never>? {
        profileLifecycle
    }

    /// The app entered the background: the socket closes after the 10 s grace.
    func background() {
        isAppActive = false
        sceneActivity(false)
        guard let coordinator = parts?.coordinator else { return }
        Task { await coordinator.enterBackground() }
    }

    /// A content-available push arrived: run the pull path for at most `pushDrainBudget`, notifying each conversation
    /// at most once. True when it stored at least one new text.
    func handlePush(presentedRemotely: Bool = false) async throws -> Bool {
        if presentedRemotely {
            remoteAlertDrains += 1
        }
        defer {
            if presentedRemotely {
                remoteAlertDrains -= 1
            }
        }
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

    /// `PUT /accounts/push` for `token` on `platform` (`apns`, or `apns-voip` for the PushKit token, MSGR-8.5-IOS),
    /// retried on a transient failure up to `pushTokenAttempts` times with the `UploadBackoff` delays; true once the
    /// server confirmed it. A permanent refusal (401, 4xx) or a cancelled wait stops at once. The token is never
    /// logged, and no error carries it.
    @discardableResult
    func uploadPushToken(_ token: Data, platform: String = PushTokenRequest.apns) async -> Bool {
        let encodedToken = token.map { String(format: "%02x", $0) }.joined()
        let request = PushTokenRequest(
            platform: platform, token: encodedToken,
            alertNotifications: platform == PushTokenRequest.apns ? true : nil
        )
        for attempt in 1 ... Self.pushTokenAttempts {
            do {
                try await client.setPushToken(request)
                confirm(token, platform: platform)
                return true
            } catch MsgrAPIError.http(status: 400, _) where platform == PushTokenRequest.apns {
                // A server rollback may predate alert capability. Preserve legacy silent delivery and its local banner.
                do {
                    try await client.setPushToken(PushTokenRequest(platform: platform, token: encodedToken))
                    confirm(token, platform: platform)
                    return true
                } catch {
                    return false
                }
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

    /// Records the server's confirmation of `token` on `platform`, unless a newer token replaced it meanwhile.
    private func confirm(_ token: Data, platform: String) {
        if platform == PushTokenRequest.apnsVoIP {
            if voipToken == nil || voipToken == token {
                confirmedVoIPToken = token
            }
        } else if pushToken == nil || pushToken == token {
            confirmedPushToken = token
        }
    }

    /// Signing out (re-registering): unregister the push token (best-effort) and stop delivery for good.
    func signOut() async {
        endBannerSession()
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

    /// A text was stored (the coordinator's `onNewText`): show the in-app banner while active (MSGR-19.2-IOS),
    /// else post its local notification — with the text as its body only when `previewAllowed` says so at post time.
    /// MSGR-4.20/4.24-IOS: during an alert push's drain the banner is posted whether or not a preview is allowed, since
    /// the extension shows nothing, with no sound, for a message this drain stored first (an Undecryptable or
    /// Unsupported row too: "New message"); one the extension showed itself (`wasExtensionNotified`) gets no banner.
    /// MSGR-20.8-IOS: while the app is active the eligible message plays the in-app incoming cue instead
    /// (DeliveryModel+Sounds.swift), independent of the banner path below — started, never awaited here, as is the
    /// banner decision, so neither database read can hold the coordinator's ack or the drain.
    func newText(messageID: String) async {
        if isAppActive {
            startIncomingSound(messageID: messageID)
            foregroundMessage(messageID: messageID)
            return
        }
        await notifyInBackground(messageID: messageID)
    }

    /// The local-notification path of `newText`: only while the app is not active.
    private func notifyInBackground(messageID: String) async {
        guard !isAppActive, let notifier, let parts else { return }
        let revision = foregroundRevision
        let messages = parts.messages
        // MSGR-4.21-IOS: the Notification Service Extension already showed this message; a banner is a duplicate.
        let shownByExtension = await Self.extensionNotified(
            messageID: messageID,
            lookup: { try? messages.wasExtensionNotified(messageID: $0) }
        )
        guard !shownByExtension else { return }
        let lookup: @Sendable (String) -> String? = { try? messages.notificationTitle(messageID: $0) }
        var title = await Self.notificationTitle(messageID: messageID, lookup: lookup)
        if title == ConversationPresenter.name(nil), let refresher = parts.profiles?.refresher {
            // Untitled: the text may just have shared the sender's key. Give the profile fetch a bounded moment.
            await Self.waitBriefly(Self.profileWaitBudget, sleep: sleep) { await refresher.refreshPending() }
            title = await Self.notificationTitle(messageID: messageID, lookup: lookup)
        }
        // MSGR-11.97-IOS: skip coalesced preview reads; admission after preparation remains authoritative.
        guard coalescer.wouldAdmit(title) else { return }
        let candidate = await Self.previewCandidate(
            messageID: messageID,
            previewsOn: messagePreviews,
            storedAppLock: storedAppLock,
            lookup: { try? messages.notificationPreview(messageID: $0) }
        )
        // The lookups suspended: the app may have become active meanwhile.
        guard !isAppActive else { return }
        // A foreground visit may have disabled previews since the off-main snapshot was read.
        // Keep the notification and its route, but never publish text from that stale snapshot.
        let preview = revision == foregroundRevision && previewAllowed(candidate) ? candidate.text : nil
        // An alert drain (MSGR-4.24-IOS): the extension completes the push with no sound, so the wake's FIRST banner
        // plays the push's one sound and any later banner of the same wake is silent.
        let silent = remoteAlertDrains > 0 && coalescer.hasNotifiedInWake
        guard coalescer.admits(title) else { return }
        await notifier.notify(title: title, preview: preview, messageID: messageID, silent: silent)
    }
}
