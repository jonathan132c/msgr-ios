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
    /// posts it without a sound (MSGR-4.24-IOS; since MSGR-4.27-IOS `DeliveryModel` posts no alert-push banner, so it
    /// always asks for the sound).
    /// True only when the notification center accepted the request. A refused post must remain unannounced.
    @discardableResult
    func notify(title: String, preview: String?, messageID: String, silent: Bool) async -> Bool
    /// MSGR-4.27-IOS: withdraw a pending post whose ownership expiry handed to the original alert.
    func withdraw(messageID: String)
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
/// - MSGR-32.8-IOS: 4403 (this device was unlinked) is terminal too: `state` becomes `.unlinked` and the notice goes to
///   the ONE `DeviceUnlink` (`unlink`), which stops this model through `signOut`, erases the device and shows the link
///   screen; no banner.
/// - MSGR-20.8-IOS: while the app is active an eligible new message plays the in-app incoming cue (`MessageSounding`,
///   at most once per second; DeliveryModel+Sounds.swift) — never a local notification; MSGR-19.2-IOS shows the
///   in-app banner (`inAppBanner`, DeliveryModel+InAppBanner.swift) beside it.
/// - MSGR-19.5-IOS: a peer's reaction to this account's message (`reaction`, DeliveryModel+Reactions.swift) shows the
///   in-app banner while active, else posts a local notification ("<name> liked / disliked / loves / reacted to your
///   message") — never during an alert push's drain (the extension announces it from the store) and never once either
///   process announced it.
/// - A new text posts a local notification only while the app is not active (checked again after the title lookup,
///   which reads the database off the main actor); the notification carries the conversation's title (or "Unknown")
///   and, as its body, the literal "New message" unless a preview is allowed. During a push wake a conversation title
///   is notified at most once (`NewMessageCoalescer`), so a backlog drain does not post one banner per stored text.
/// - MSGR-4.10-IOS: the body is the locally decrypted text ONLY while "Show message text" is on and the app lock does
///   not require authentication, decided at post time and failing CLOSED (DeliveryModel+Preview.swift).
/// - MSGR-4.27-IOS: an alert push's drain (`handlePush(presentedRemotely: true)`) posts NO banner — the push's own
///   presentation (the extension's toggle-honoring rewrite, or the original on failure) is the message's one
///   notification. A message the extension announced (`extension_notified`) gets no banner either, and what this model
///   announces (a banner, the active app's cue) is marked there. Each foreground re-fetches every live observation,
///   since the extension writes from another process.
/// - A push wake's drain is time-limited (`pushDrainBudget`) and `stopProtectedPushDrain` (task expiry) ends it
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
    /// MSGR-32.8-IOS: the coordinator the unlink notice (close 4403) goes to; nil on a launch that builds none.
    @ObservationIgnored weak var unlink: DeviceUnlink?

    @ObservationIgnored private let client: MsgrClient
    @ObservationIgnored let messagePreviews: @Sendable () -> Bool?
    @ObservationIgnored let storedAppLock: @Sendable () -> Bool?
    @ObservationIgnored private let makeParts: @Sendable (Hooks) throws -> Parts
    @ObservationIgnored let notifier: (any NewMessageNotifying)?
    /// MSGR-4.27-IOS: the final off-main notified lookup, injectable to reproduce suspension before registration.
    @ObservationIgnored var finalNotificationLookup: @Sendable (String, MessageStore) async -> Bool = { id, messages in
        await DeliveryModel.extensionNotified(
            messageID: id, lookup: { try? messages.wasExtensionNotified(messageID: $0) }
        )
    }

    @ObservationIgnored private let authorizer: (any NotificationAuthorizing)?
    @ObservationIgnored private let registerForPush: @MainActor () -> Void
    @ObservationIgnored let sleep: UploadBackoff.Sleeper
    @ObservationIgnored private(set) var parts: Parts?
    /// Live delivery's download passes, one at a time; nil until `parts` has a downloader.
    @ObservationIgnored private var downloads: DownloadPassCoalescer?
    @ObservationIgnored private(set) var isAppActive = false
    /// MSGR-20.8-IOS: the in-app incoming cue's player, application state and coalescing (DeliveryModel+Sounds.swift).
    @ObservationIgnored let soundCue: IncomingSoundCue
    /// A foreground visit can change privacy settings while a notification lookup is suspended.
    @ObservationIgnored private(set) var foregroundRevision: UInt64 = 0
    @ObservationIgnored private var askedForNotifications = false
    /// One banner per conversation per wake (DeliveryModel+Banner.swift admits and cancels).
    @ObservationIgnored var coalescer = NewMessageCoalescer()
    /// Alert drains in flight (MSGR-4.27-IOS): while one runs, a stored message gets no banner here.
    @ObservationIgnored private(set) var remoteAlertDrains = 0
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

    /// The shared lifecycle holds background time until the socket has stopped after its one grace timer.
    func background(lifecycle: BackgroundDatabaseLifecycle? = nil) {
        isAppActive = false
        sceneActivity(false)
        guard let lifecycle else {
            if let coordinator = parts?.coordinator {
                Task { await coordinator.enterBackground() }
            }
            return
        }
        lifecycle.background(
            close: { [weak self] sleep in await self?.finishBackgroundGrace(sleep: sleep) ?? true },
            stop: { [weak self] in await self?.stopBackgroundDelivery() }
        )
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
    /// MSGR-32.8-IOS: `clearingPushToken` false (the unlink path: the server already dropped this device, so the
    /// request could only be answered 401) skips the server call.
    func signOut(clearingPushToken: Bool = true) async {
        endBannerSession()
        if clearingPushToken {
            try? await client.clearPushToken()
        }
        await parts?.coordinator.disconnect()
        await parts?.stopAccountState()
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
            onAttachmentAcked: { [weak self] in await self?.downloadAttachments() },
            onReaction: { [weak self] notice in await self?.reaction(notice) },
            onUnlinked: { [weak self] in await self?.unlinked() }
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

    /// MSGR-32.8-IOS: the unlink notice (close 4403) goes to the ONE `DeviceUnlink`, which stops this model, erases the
    /// device and shows the link screen. Without a coordinator (a phone, a UI-test launch) nothing is erased.
    func unlinked() async {
        state = .unlinked
        await unlink?.noticeArrived()
    }

    /// A text was stored (the coordinator's `onNewText`): show the in-app banner while active (MSGR-19.2-IOS),
    /// else post its local notification — with the text as its body only when `previewAllowed` says so at post time.
    /// MSGR-4.27-IOS: never during an alert push's drain, never for a message the extension showed; what it announces
    /// (the local notification, or while active the in-app banner / cue) is marked, so the extension never repeats it.
    /// MSGR-20.8-IOS: while the app is active the eligible message plays the in-app incoming cue instead
    /// (DeliveryModel+Sounds.swift), independent of the banner path below — started, never awaited here, as is the
    /// banner decision, so neither database read can hold the coordinator's ack or the drain.
    func newText(messageID: String) async {
        if isAppActive {
            startIncomingSound(messageID: messageID)
            foregroundMessage(messageID: messageID)
            // MSGR-4.27-IOS: seen in the running app — its one presentation (marked, never awaited here). Marked
            // only once the in-app banner decided, whose lookup suppresses an already-marked message.
            if let messages = parts?.messages {
                let banner = inAppBanner
                Task {
                    await banner.settled()
                    await Self.markAnnounced(messageID, in: messages)
                }
            }
            return
        }
        // The local-notification path (DeliveryModel+Banner.swift).
        await notifyInBackground(messageID: messageID)
    }
}
