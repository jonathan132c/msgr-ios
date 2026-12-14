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
    /// MSGR-4.32-IOS: the input that decided `preview` (recorded when the alert completes, never shown).
    public let reason: NotificationBodyReason
    /// MSGR-33.10-IOS: the message's chat is locked on this device. The notification then carries NO title, no sender
    /// and no text — only "New message" and the tap route — however the preview settings read.
    public var isLocked = false

    /// The content-free rewrite of a locked chat's message `messageID` (`MessageNotificationContent.applyLocked`).
    static func locked(messageID: String) -> NotificationRewrite {
        NotificationRewrite(
            title: NotificationPayload.lockedTitle,
            preview: nil,
            messageID: messageID,
            reason: NotificationBodyReason(.screenshotLocked),
            isLocked: true
        )
    }
}

/// What one extension run decided for its push (MSGR-4.24/4.27-IOS): explicit outcomes, never one optional,
/// because "the drain found nothing new" and "the drain failed" call for opposite notifications.
public enum ExtensionOutcome: Equatable, Sendable {
    /// Show this rewrite in place of the relay's generic alert: of what this run stored, or (MSGR-4.27-IOS) of the
    /// message the app's wake stored first and nobody announced yet.
    case rewrite(NotificationRewrite)
    /// MSGR-4.27-IOS: nothing was left unannounced because the APP already bannered the push's message (a backgrounded
    /// socket or a silent wake) and that banner is still on screen. The run removed the app's banner; the caller shows
    /// this rewrite of the same message, through the same gate, WITHOUT a sound (the banner already sounded) — so the
    /// push's presentation replaces the banner instead of standing beside it, and no empty content is relied on.
    case replaceAppBanner(NotificationRewrite)
    /// The drain ran to its end, stored nothing to announce, found no stored message left unannounced and no app
    /// banner on screen to replace: the push brought only receipts or typing indicators (which the relay does not
    /// alert for), or its message's notification was already dismissed. The caller completes with an empty content.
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
/// - A drain that COMPLETED and stored no new text and nothing unannounced (MSGR-4.24-IOS) — the app's wake stored
///   these envelopes first (duplicates here, or gone from the mailbox), or the push carried only receipts / typing —
///   announces, since MSGR-4.27-IOS, the newest stored message nobody announced yet
///   (`MessageStore.newestUnannouncedIncomingMessageID`, within `appStoredLookback`): the app's alert drain posts no
///   banner, so this rewrite is the message's ONE, toggle-honoring notification. With no such message, an APP banner
///   still on screen for a recent message (its socket / silent-wake banner came first) is removed and replaced by a
///   silent rewrite of the same message (`.replaceAppBanner`). Only with neither is it `.nothingNew`.
/// - MSGR-19.5-IOS: a peer's reaction to this account's message is announce-free for the drain (`isUnannounced`) and
///   announced from the store instead: with no message to rewrite, the newest reaction still owed a notification
///   (this run's or the app's wake's, `MessageStore.newestOwedReaction`) is rewritten as "<name> liked / disliked /
///   loves / reacted to your message" (ExtensionDelivery+Reactions.swift) before an app banner is considered; a
///   reaction nobody is owed — a removal, a reaction to the peer's own message — leaves a completed drain
///   `.nothingNew`.
/// - Every envelope is processed under the App Group's `CrossProcessLock`, shared with the app's coordinator.
/// - Only `prekey` / `ciphertext` envelopes and `typing` ones (MSGR-4.22-IOS: the same typing document a `prekey` /
///   `ciphertext` envelope carried before the tag, so the extension keeps applying it as it did) are processed: the
///   drain skips a call or own-device sync envelope, which only the app can act on (a call must ring through CallKit),
///   leaving it unacked, and goes on with later envelopes.
/// - Only the message the rewrite announces is marked extension-notified in the store, so the app posts no second
///   banner for it and no later run names it again; a message stored but not named (an older one, another
///   conversation's) is never marked as shown.
/// - The preview is the shared fail-closed gate over the STORED settings: "Show message text" and the App lock flag (an
///   extension has no `AppLockController`, so an enabled lock counts as requiring authentication, as at a cold launch).
/// - Nothing here logs. MSGR-4.32-IOS: a rewrite carries the input that decided its body and a `.failed` run names
///   its cause (`failureReason`); `NotificationServiceCore` hands that reason, and only it, to the recorder.
public actor ExtensionDelivery {
    /// The envelope types the extension processes; anything else is left to the app.
    public static let processedTypes: Set<String> = ["prekey", "ciphertext", TypingEnvelope.type]

    let environment: NotificationServiceEnvironment
    private var coordinator: DeliveryCoordinator?
    private var announcementWait: Task<Bool, Never>?
    private var bannerReplacement: Task<ExtensionOutcome, Never>?
    private var announcementLock: CrossProcessLock?
    private var bannerHandoff: NotificationBannerHandoff?
    private var messages: MessageStore?
    private var processingCheckpoint: Int64?
    /// Selected by the drain BEFORE waiting on app notification ownership. Before that boundary, cleanup considers
    /// only messages committed since this run began, never a pre-existing banner's registration.
    private var announcingMessageID: String?
    private var replacingMessageID: String?
    private var withdrawnMessageIDs = Set<String>()
    private var expiryCleanupFinished = false
    private(set) var stopped = false
    /// MSGR-4.32-IOS: the first cause recorded for a `.failed` run (see `failureReason`, ExtensionDelivery+Failure).
    var failure: NotificationBodyReason?

    public init(environment: NotificationServiceEnvironment) {
        self.environment = environment
    }

    /// Stops the run at its next envelope boundary (the extension's time is about to expire); `run` then answers
    /// `.failed`, never `.nothingNew`.
    public func stop() async {
        stopped = true
        announcementWait?.cancel()
        await coordinator?.stopDrain()
        environment.drainStopped()
    }

    /// MSGR-4.27-IOS: failure and expiry never join a notification-center callback. Revoke the app's pending post and
    /// withdraw its stable request, then release our ownership. The app withdraws a late post when it resumes too.
    public func stopBeforeOriginalAlert() async {
        await stop()
        bannerReplacement?.cancel()
        // GET may still be suspended while a socket / silent wake stores, posts AND marks this push's message.
        // Re-read the committed arrivals, including notified rows, rather than relying on a stale early selection.
        // An older banner A is outside this checkpoint and must survive an unfetched alert B's failure or expiry.
        if announcingMessageID == nil, let messages, let processingCheckpoint {
            announcingMessageID = try? messages.newestAnnounceableIncomingMessageID(
                processedAfter: processingCheckpoint
            )
        }
        let withdrawn = Set([announcingMessageID, replacingMessageID].compactMap(\.self))
        for messageID in withdrawn {
            bannerHandoff?.revoke(messageID: messageID)
            if withdrawnMessageIDs.insert(messageID.lowercased()).inserted {
                environment.appBanners.discardAppBanner(messageID: messageID)
            }
        }
        expiryCleanupFinished = true
        announcementLock?.release()
    }

    /// Drains, stores and decides what the push shows: a rewrite, nothing (`.nothingNew`), or the original alert
    /// (`.failed`).
    public func run() async -> ExtensionOutcome {
        let outcome = await drainAndDecide()
        // MSGR-4.32-IOS: a run that ended stopped failed BECAUSE of the expiry, whatever step noticed it first.
        if outcome == .failed, stopped {
            failure = NotificationBodyReason(.drainExpired)
        }
        return outcome
    }

    private func drainAndDecide() async -> ExtensionOutcome {
        guard let opened = openForRun() else { return .failed }
        let messages = MessageStore(database: opened.database)
        guard recordCleanupBoundary(messages) else { return .failed }
        let coordinator = makeCoordinator(
            database: opened.database, messages: messages, client: opened.client,
            credential: opened.credential, root: opened.root
        )
        self.coordinator = coordinator
        guard let drained = await drainForRun(coordinator) else { return .failed }
        let preferences = PreferencesStore(database: opened.database)
        guard selectAnnouncement(stored: drained.newTexts, messages: messages, preferences: preferences)
        else { return .failed }
        let announcementLock = messages.makeNotificationLock()
        self.announcementLock = announcementLock
        // A pending app banner owns this decision until its async post and mark finish. The envelope timeout must
        // not turn this contention into an original alert beside that banner (MSGR-4.27-IOS).
        guard await acquireAnnouncementLock(announcementLock) else {
            announcementLock.release()
            return .failed
        }
        defer { announcementLock.release() }
        guard !drained.newTexts.isEmpty else {
            return await announceStoredByApp(
                messages: messages, preferences: preferences, banners: environment.appBanners, now: Date()
            )
        }
        guard let rewrite = Self.rewrite(for: drained.newTexts, messages: messages, preferences: preferences),
              let alreadyAnnounced = try? messages.wasExtensionNotified(messageID: rewrite.messageID)
        else { return .failed }
        announcingMessageID = rewrite.messageID
        if alreadyAnnounced {
            let since = Int64(Date().timeIntervalSince1970 * 1000) - Self.appStoredLookback.components.seconds * 1000
            return await replaceAppBanner(
                messages: messages, preferences: preferences, banners: environment.appBanners, since: since
            )
        }
        return Self.announce(rewrite, messages: messages)
    }

    /// A registration alone cannot associate an existing banner with this alert. Save a committed-arrival boundary
    /// instead: cleanup can discover a message stored DURING the drain without revoking an older one.
    private func recordCleanupBoundary(_ messages: MessageStore) -> Bool {
        self.messages = messages
        bannerHandoff = messages.notificationBannerHandoff()
        guard let checkpoint = try? messages.notificationProcessingCheckpoint() else { return false }
        processingCheckpoint = checkpoint
        return true
    }

    /// Establish the expiry route before the notification-lock wait. The app may own that lock while suspended
    /// in its final notified lookup, before a banner registration exists at all. A completed banner registration
    /// is only a fallback hint when this drain has no new or unannounced message, and its row must still qualify.
    private func selectAnnouncement(
        stored: [String],
        messages: MessageStore,
        preferences: PreferencesStore
    ) -> Bool {
        if let rewrite = Self.rewrite(for: stored, messages: messages, preferences: preferences) {
            announcingMessageID = rewrite.messageID
        } else {
            do {
                announcingMessageID = try storedAnnouncement(messages: messages)
            } catch {
                failure = failure ?? NotificationBodyReason(.storeFailed, error: error)
                return false
            }
        }
        environment.announcementSelected(announcingMessageID)
        return true
    }

    /// The bounded fallback only after a successful drain. Before its result, a recent registration can belong to
    /// an unrelated message whose sole notification this alert's original would not replace.
    private func storedAnnouncement(messages: MessageStore) throws -> String? {
        let since = Int64(Date().timeIntervalSince1970 * 1000) - Self.appStoredLookback.components.seconds * 1000
        if let unannounced = try messages.newestUnannouncedIncomingMessageID(processedSince: since) {
            return unannounced
        }
        guard let registered = bannerHandoff?.registeredMessageID(recentWithin: Self.appStoredLookback),
              try messages.isRecentAnnounceableIncomingMessage(messageID: registered, processedSince: since),
              try messages.wasExtensionNotified(messageID: registered)
        else { return nil }
        return registered
    }

    /// Notification ownership follows the current announcer's completion instead of the envelope timeout. Keep the
    /// wait cancellable by both `stop()` (service expiry) and cancellation of the caller's task.
    private func acquireAnnouncementLock(_ lock: CrossProcessLock) async -> Bool {
        guard !stopped else { return false }
        let waiting = Task { await lock.acquireForNotification() }
        announcementWait = waiting
        let acquired = await withTaskCancellationHandler {
            await waiting.value
        } onCancel: {
            waiting.cancel()
        }
        announcementWait = nil
        return acquired && !stopped
    }

    /// MSGR-4.27-IOS: the drain completed with nothing new because the app's wake stored this push's message first —
    /// and since then the app's alert drain posts no banner, so this push must announce it: the newest stored message
    /// nobody announced yet, through the same gate. With none, an app banner still on screen for a recent message
    /// (the app's socket / silent-wake banner announced it first) is REPLACED: removed, and the same message shown
    /// once more in its place, silently (`.replaceAppBanner`) — never an empty content beside it. Only with neither
    /// (a receipts / typing push, or a notification already dismissed) is it `.nothingNew`; an unreadable store is
    /// `.failed` (the original). The caller holds the notification lock through selection, marking and replacement.
    private func announceStoredByApp(
        messages: MessageStore,
        preferences: PreferencesStore,
        banners: any AppBannerReplacing,
        now: Date
    ) async -> ExtensionOutcome {
        let lookbackMilliseconds = Self.appStoredLookback.components.seconds * 1000
        let since = Int64(now.timeIntervalSince1970 * 1000) - lookbackMilliseconds
        let found: String?
        do {
            found = try messages.newestUnannouncedIncomingMessageID(processedSince: since)
        } catch {
            return failed(NotificationBodyReason(.storeFailed, error: error))
        }
        guard let messageID = found else {
            // MSGR-19.5-IOS: no message left, but a peer's reaction to this account's message may still be owed.
            if let reaction = Self.announceOwedReaction(messages: messages, since: since) {
                return reaction
            }
            return await replaceAppBanner(messages: messages, preferences: preferences, banners: banners, since: since)
        }
        announcingMessageID = messageID
        guard let rewrite = Self.rewrite(for: [messageID], messages: messages, preferences: preferences) else {
            return .failed
        }
        return Self.announce(rewrite, messages: messages)
    }

    /// MSGR-4.27-IOS: the newest app banner on screen whose message is a recent incoming one is removed and its
    /// message rewritten through the same gate, even if read: leaving that banner beside empty push content still
    /// depends on the ungranted filtering entitlement. A banner for a known old or unknown row is left alone. A
    /// stopped run or unreadable store still fails, but removes the candidate before the original alert replaces it.
    private func replaceAppBanner(
        messages: MessageStore,
        preferences: PreferencesStore,
        banners: any AppBannerReplacing,
        since: Int64
    ) async -> ExtensionOutcome {
        let replacement = Task {
            await finishAppBannerReplacement(
                messages: messages, preferences: preferences, banners: banners, since: since
            )
        }
        bannerReplacement = replacement
        return await replacement.value
    }

    private func finishAppBannerReplacement(
        messages: MessageStore,
        preferences: PreferencesStore,
        banners: any AppBannerReplacing,
        since: Int64
    ) async -> ExtensionOutcome {
        let delivered = await banners.deliveredAppBannerMessageIDs()
        guard !expiryCleanupFinished else { return .failed }
        for messageID in delivered {
            // A drain that selected B must never replace or revoke A's independent notification.
            if let announcingMessageID, announcingMessageID.lowercased() != messageID.lowercased() {
                continue
            }
            guard !stopped else {
                replacingMessageID = messageID
                await withdrawAppBanner(messageID: messageID, banners: banners)
                return .failed
            }
            let replaceable: Bool
            do {
                replaceable = try messages.isRecentAnnounceableIncomingMessage(
                    messageID: messageID, processedSince: since
                )
            } catch {
                // The original alert is now this candidate's fallback. Leaving its app banner on screen would
                // duplicate that alert; removal needs only the notification center's local route, not the store.
                replacingMessageID = messageID
                await withdrawAppBanner(messageID: messageID, banners: banners)
                return .failed
            }
            guard replaceable else { continue }
            announcingMessageID = messageID
            replacingMessageID = messageID
            await withdrawAppBanner(messageID: messageID, banners: banners)
            guard !stopped else { return .failed }
            // Removal suspends: settings may have changed while the notification center was answering. Read the
            // fail-closed gate afterward, keeping the same message's title and tap route (MSGR-4.27-IOS).
            guard let rewrite = Self.rewrite(for: [messageID], messages: messages, preferences: preferences)
            else { return .failed }
            return .replaceAppBanner(rewrite)
        }
        return stopped ? .failed : .nothingNew
    }

    /// A failure after replacement has removed its candidate still revokes late app posts, but need not issue the
    /// same removal again. An in-flight removal is not recorded until it returns, so expiry can still bypass it.
    private func withdrawAppBanner(messageID: String, banners: any AppBannerReplacing) async {
        // Retire under ownership, before removal suspends: expiry may release the lock during that callback.
        bannerHandoff?.retireRegistration(messageID: messageID)
        await banners.removeAppBanners(messageID: messageID)
        withdrawnMessageIDs.insert(messageID.lowercased())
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
}
