import Foundation
import MsgrConversationFeature
import MsgrNotificationService
import MsgrStorage

/// The banner path of `DeliveryModel.newText` (MSGR-4.7/4.10/4.27-IOS): one toggle-honoring local banner per
/// conversation per wake, never during an alert push's drain and never for a message already announced.
extension DeliveryModel {
    /// The banner path of `newText`: only while the app is not active, and never during an alert push's drain.
    func notifyInBackground(messageID: String) async {
        guard !isAppActive, let parts else { return }
        // MSGR-4.27-IOS: an alert push's own presentation (the extension's rewrite, or the original on failure) is the
        // message's ONE notification; a banner here was the duplicate. Left unmarked, so the extension announces it.
        guard remoteAlertDrains == 0, notifier != nil else { return }
        let revision = foregroundRevision
        let messages = parts.messages
        guard let prepared = await prepareBanner(messageID: messageID, parts: parts) else { return }
        // MSGR-4.27-IOS: the lookups suspended. Serialize the final check, post and mark with the extension's
        // selection / rewrite, so a completed alert drain cannot hide an announcement that happened meanwhile.
        let announcementLock = messages.makeNotificationLock()
        // A silent / legacy wake has no remote presentation to fall back to. Retain its callback (and therefore
        // its unacked envelope) while the other announcement finishes, rather than dropping it after five seconds.
        let acquired = await announcementLock.acquireForNotification()
        // A file open / flock error is not contention: no owner can release it for us. Preserve the silent / legacy
        // wake's sole banner with the same final checks below. Cancellation still abandons this callback.
        guard acquired || !Task.isCancelled else { return }
        defer { announcementLock.release() }
        await announceOwned(messageID: messageID, prepared: prepared, revision: revision, messages: messages)
    }

    /// What the banner path prepared before taking notification ownership: the final title, and the preview
    /// candidate unless the row was coalesced.
    private struct PreparedBanner {
        let title: String
        let candidate: PreviewCandidate?
    }

    /// The off-main lookups before ownership; nil when the extension already showed the message.
    private func prepareBanner(messageID: String, parts: Parts) async -> PreparedBanner? {
        let messages = parts.messages
        // MSGR-33.10-IOS: a locked chat's banner carries no name and no text: the empty title (which
        // `LocalMessageNotifier` builds as `applyLocked`) and no preview candidate, decided before anything of the
        // chat is read. One such banner covers every locked chat of the wake, since they share the empty title.
        let locked = await Task.detached { messages.isScreenshotLocked(messageID: messageID) }.value
        if locked {
            return PreparedBanner(
                title: NotificationPayload.lockedTitle,
                candidate: PreviewCandidate(previewsOn: false, storedAppLock: nil, text: nil)
            )
        }
        let lookup: @Sendable (String) -> String? = { try? messages.notificationTitle(messageID: $0) }
        var title = await Self.notificationTitle(messageID: messageID, lookup: lookup)
        // MSGR-11.97-IOS: a coalesced titled row stops preparing here (no extension-notified or preview reads); an
        // untitled one is keyed after the profile wait below. MSGR-4.27-IOS: it is still marked under ownership,
        // since the wake's banner of its conversation covers it.
        if title != ConversationPresenter.name(nil), !coalescer.wouldAdmit(title) {
            return PreparedBanner(title: title, candidate: nil)
        }
        // MSGR-4.21-IOS: the Notification Service Extension already showed this message; a banner is a duplicate.
        let shownByExtension = await Self.extensionNotified(
            messageID: messageID,
            lookup: { try? messages.wasExtensionNotified(messageID: $0) }
        )
        guard !shownByExtension else { return nil }
        if title == ConversationPresenter.name(nil), let refresher = parts.profiles?.refresher {
            // Untitled: the text may just have shared the sender's key. Give the profile fetch a bounded moment.
            await Self.waitBriefly(Self.profileWaitBudget, sleep: sleep) { await refresher.refreshPending() }
            title = await Self.notificationTitle(messageID: messageID, lookup: lookup)
        }
        guard coalescer.wouldAdmit(title) else { return PreparedBanner(title: title, candidate: nil) }
        let candidate = await Self.previewCandidate(
            messageID: messageID,
            previewsOn: messagePreviews,
            storedAppLock: storedAppLock,
            lookup: { try? messages.notificationPreview(messageID: $0) }
        )
        return PreparedBanner(title: title, candidate: candidate)
    }

    /// MSGR-4.27-IOS: the final decision, under notification ownership: post at most one banner and mark.
    private func announceOwned(
        messageID: String,
        prepared: PreparedBanner,
        revision: UInt64,
        messages: MessageStore
    ) async {
        let title = prepared.title
        // A row still coalesced skips the notified read: marking an announced message again changes nothing.
        if prepared.candidate != nil || coalescer.wouldAdmit(title) {
            let alreadyAnnounced = await finalNotificationLookup(messageID, messages)
            guard !alreadyAnnounced else { return }
        }
        guard !isAppActive else { return await Self.markAnnounced(messageID, in: messages) }
        // An alert drain may still own this message even if its extension has not marked it yet.
        guard remoteAlertDrains == 0 else { return }
        // One banner per conversation per wake: a later message of it is covered by that banner.
        if coalescer.admits(title) {
            // Admitted after all (the covering post was refused meanwhile): fail closed to "New message".
            let candidate = prepared.candidate ?? PreviewCandidate(previewsOn: false, storedAppLock: nil, text: nil)
            guard await postBanner(
                messageID: messageID, title: title, candidate: candidate, revision: revision, messages: messages
            ) else {
                coalescer.cancelAdmission(title)
                return
            }
        }
        await Self.markAnnounced(messageID, in: messages)
    }

    /// MSGR-4.27-IOS: called under notification ownership. All handoff I/O runs off the main actor, in order with
    /// posting. False means posting failed or an alert drain took over and still owes this message's notification.
    private func postBanner(
        messageID: String,
        title: String,
        candidate: PreviewCandidate,
        revision: UInt64,
        messages: MessageStore
    ) async -> Bool {
        guard let notifier else { return false }
        let handoff = messages.notificationBannerHandoff()
        let revoked = await Task.detached {
            handoff.register(messageID: messageID)
            return handoff.isRevoked(messageID: messageID)
        }.value
        // Registration suspended: repeat the foreground / alert ownership and privacy checks at post time.
        let alertOwnsMessage = !revoked && !isAppActive && remoteAlertDrains > 0
        var announced = revoked || isAppActive
        if !revoked, !isAppActive, !alertOwnsMessage {
            let preview = revision == foregroundRevision && previewAllowed(candidate) ? candidate.text : nil
            announced = await notifier.notify(title: title, preview: preview, messageID: messageID, silent: false)
        }
        // Expiry never waits for the center's add callback. Withdraw even a post that completed after the original
        // alert was handed back; a revocation written before registration is checked by the same path.
        let revokedAfterPost = await Task.detached { handoff.isRevoked(messageID: messageID) }.value
        if revokedAfterPost {
            notifier.withdraw(messageID: messageID)
        }
        await Task.detached { handoff.finish(messageID: messageID) }.value
        return !alertOwnsMessage && (announced || revokedAfterPost)
    }
}
