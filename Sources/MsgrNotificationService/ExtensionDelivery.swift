import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrSecurity
import MsgrStorage

/// What the extension shows instead of the relay's generic alert: already gated (MSGR-4.21-IOS).
public struct NotificationRewrite: Equatable, Sendable {
    /// The conversation's title, trimmed ("Unknown" when untitled or blank; `NotificationPayload.title(from:)`).
    public let title: String
    /// The decrypted text, ONLY when the preview gate allowed it; nil keeps "New message".
    public let preview: String?
    /// The stored message's random local id — the tap route, whether or not the text is shown.
    public let messageID: String
}

/// What one extension run decided for its push (MSGR-4.24-IOS): three outcomes, never collapsed into one optional,
/// because "the drain found nothing new" and "the drain failed" call for opposite notifications.
public enum ExtensionOutcome: Equatable, Sendable {
    /// Show this rewrite in place of the relay's generic alert.
    case rewrite(NotificationRewrite)
    /// The drain ran to its end and stored nothing to announce: the app (or an earlier run) already stored and
    /// announced these envelopes, or the push brought only duplicates, receipts or typing indicators. The caller
    /// completes SILENTLY, so the push adds no second notification beside the app's own banner.
    case nothingNew
    /// Something was missing or failed, or the drain did not reach its end: the caller shows the ORIGINAL alert.
    case failed
}

/// One run of the extension's delivery (MSGR-4.21-IOS): the app's OWN pull path — `DeliveryCoordinator` →
/// `EnvelopeProcessor` → `MessageStore`, `GET /messages`, decrypt, one transaction, ack only after commit — over the
/// shared database, built lean: no socket, no call coordinator, no attachment download, no profile fetch, so it fits
/// the extension's ~24 MB.
///
/// Invariants:
/// - Answers `.failed` — the caller shows the ORIGINAL alert — whenever anything is missing or fails: no
///   container, no registration or key readable yet, no database (never created here: `openExisting`), the lock held
///   by the app past the timeout, a network or storage failure, a run stopped by expiry, the extension-notified mark
///   not written, or a drain that did not reach its end (out of time, an envelope left for the app) or stored
///   something no text announces (an Undecryptable or Unsupported row, a reaction, poison —
///   `DrainResult.storedUnannounced`). Nothing is dropped: what was not acked stays queued for the app.
/// - Answers `.nothingNew` (MSGR-4.24-IOS) ONLY for a drain that COMPLETED and stored no new text and nothing
///   unannounced — the app already stored these envelopes (they are duplicates here, or gone from the mailbox), or the
///   push carried only receipts / typing indicators. The app announces what it stored itself, so the caller shows
///   nothing more.
/// - Every envelope is processed under the App Group's `CrossProcessLock`, shared with the app's coordinator.
/// - Only `prekey` / `ciphertext` envelopes and `typing` ones (MSGR-4.22-IOS: the same typing document a `prekey` /
///   `ciphertext` envelope carried before the tag, so the extension keeps applying it as it did) are processed: the
///   drain skips a call or own-device sync envelope, which only the app can act on (a call must ring through CallKit),
///   leaving it unacked, and goes on with later envelopes.
/// - Only the message the rewrite announces is marked extension-notified in the store, so the app posts no second
///   banner for it; a message stored but not named (an older one, another conversation's) is never marked as shown.
/// - The preview is the shared fail-closed gate over the STORED settings: "Show message text" and the App lock flag (an
///   extension has no `AppLockController`, so an enabled lock counts as requiring authentication, as at a cold launch).
/// - Nothing here logs.
public actor ExtensionDelivery {
    /// The envelope types the extension processes; anything else is left to the app.
    public static let processedTypes: Set<String> = ["prekey", "ciphertext", TypingEnvelope.type]

    private let environment: NotificationServiceEnvironment
    private var coordinator: DeliveryCoordinator?
    private var stopped = false

    public init(environment: NotificationServiceEnvironment) {
        self.environment = environment
    }

    /// Stops the run at its next envelope boundary (the extension's time is about to expire); `run` then answers
    /// `.failed`, never `.nothingNew`.
    public func stop() async {
        stopped = true
        await coordinator?.stopDrain()
        environment.drainStopped()
    }

    /// Drains, stores and decides what the push shows: a rewrite, nothing (`.nothingNew`), or the original alert
    /// (`.failed`).
    public func run() async -> ExtensionOutcome {
        guard !stopped else { return .failed }
        environment.resumeDatabase()
        guard !stopped,
              let root = try? environment.containerRoot(),
              case let .registered(credential) = CredentialStore(keychain: environment.keychain).launchState(),
              let client = environment.makeClient(credential),
              let database = try? MsgrDatabase.openExisting(
                  at: SharedContainer.databaseURL(in: root),
                  keychain: environment.keychain
              )
        else { return .failed }
        let messages = MessageStore(database: database)
        let coordinator = makeCoordinator(
            database: database, messages: messages, client: client, credential: credential, root: root
        )
        self.coordinator = coordinator
        guard !stopped,
              let drained = try? await coordinator.drain(budget: environment.drainBudget),
              !stopped
        else { return .failed }
        guard !drained.newTexts.isEmpty else {
            return drained.completed && !drained.storedUnannounced ? .nothingNew : .failed
        }
        let preferences = PreferencesStore(database: database)
        guard let rewrite = Self.rewrite(for: drained.newTexts, messages: messages, preferences: preferences),
              (try? messages.markExtensionNotified(messageIDs: [rewrite.messageID])) != nil
        else { return .failed }
        return .rewrite(rewrite)
    }

    private func makeCoordinator(
        database: MsgrDatabase,
        messages: MessageStore,
        client: MsgrClient,
        credential: DeviceCredential,
        root: URL
    ) -> DeliveryCoordinator {
        let store = MsgrSignalProtocolStore(database: database, keychain: environment.keychain)
        let processor = EnvelopeProcessor(
            store: store,
            messages: messages,
            sender: MessageSender(store: store, messages: messages, client: client),
            localAci: credential.aci,
            localDeviceId: credential.deviceId
        )
        return DeliveryCoordinator(
            processor: processor,
            messages: messages,
            client: client,
            envelopeLock: CrossProcessLock(url: SharedContainer.deliveryLockURL(in: root)),
            lockTimeout: environment.lockTimeout,
            deferEnvelope: { !Self.processedTypes.contains($0.type) }
        )
    }

    /// The newest stored message decides the notification. Only when the gate could show text at all ("Show message
    /// text" on AND App lock off) does the newest one WITH text decide instead — a hidden text never moves the title
    /// and tap route to an older message.
    static func rewrite(
        for stored: [String],
        messages: MessageStore,
        preferences: PreferencesStore
    ) -> NotificationRewrite? {
        guard let newest = stored.last else { return nil }
        let previewsOn = try? preferences.readMessagePreviews()
        let requiresAuthentication = (try? preferences.read())?.appLock
        var chosen = newest
        var text: String?
        if previewsOn == true, requiresAuthentication == false {
            for id in stored.reversed() {
                if let candidate = try? messages.notificationPreview(messageID: id) {
                    chosen = id
                    text = candidate
                    break
                }
            }
        }
        let allowed = NotificationPreviewGate.allows(
            previewsOn: previewsOn, text: text, requiresAuthentication: requiresAuthentication
        )
        // MSGR-11.86-IOS: the app's own title rule (trimmed, "Unknown" when absent or blank), never the raw column.
        let storedTitle = try? messages.notificationTitle(messageID: chosen)
        return NotificationRewrite(
            title: NotificationPayload.title(from: storedTitle),
            preview: allowed ? text : nil,
            messageID: chosen
        )
    }
}
