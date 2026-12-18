import Foundation
import MsgrNotificationService
import MsgrStorage

/// MSGR-19.5-IOS: a peer's reaction to this account's own message (the coordinator's `onReaction`, after the
/// reaction was decrypted and committed and before its ack) raises the reactor's name over "<name> liked / disliked /
/// loves / reacted to your message" (MSGR-5.26-IOS: by the reaction's emoji), composed here from the store
/// (`NotificationPayload.reactionCopy`), never from a push.
///
/// Invariants:
/// - While the app is active: the in-app banner (MSGR-19.2-IOS) over any screen but that conversation, under the
///   banner's own gates (unlocked, no call, not muted); the reaction is then marked announced whether or not it was
///   shown, so the extension never repeats it later.
/// - While not active: one local notification (`LocalMessageNotifier`, sounding), posted and marked under the shared
///   notification lock after re-checking it was not announced — never during an alert push's drain, whose extension
///   announces the owed reaction from the store instead.
/// - Neither decision is awaited on the ack path's critical work beyond what `newText` already does: the banner
///   decision is started, never awaited; the background post runs like `notifyInBackground`.
/// - Nothing here logs.
extension DeliveryModel {
    func reaction(_ notice: ReactionNotice) async {
        guard let messages = parts?.messages else { return }
        if isAppActive {
            foregroundReaction(notice, messages: messages)
            return
        }
        await notifyReactionInBackground(notice, messages: messages)
    }

    /// The in-app banner for `notice`, keyed per reaction (`eventID`) and routed by the reacted message.
    private func foregroundReaction(_ notice: ReactionNotice, messages: MessageStore) {
        inAppBanner.updateContext(bannerContext)
        inAppBanner.receive(
            messageID: notice.messageID,
            eventID: Self.reactionEventID(notice),
            lookup: {
                await Task.detached {
                    let notification = try? messages.reactionNotification(for: notice)
                    return (notification.map(Self.bannerMessage), true)
                }.value
            },
            revalidate: { [weak self] in self?.bannerContext ?? InAppBannerContext() }
        )
        let banner = inAppBanner
        Task {
            await banner.settled()
            await Task.detached { try? messages.markReactionNotified(notice) }.value
        }
    }

    /// The local notification for `notice` while the app is not active.
    private func notifyReactionInBackground(_ notice: ReactionNotice, messages: MessageStore) async {
        // An alert push's own presentation (the extension's owed-reaction rewrite) is the reaction's ONE notification.
        guard remoteAlertDrains == 0, let notifier,
              await Self.owedReaction(notice, messages: messages) != nil
        else { return }
        let lock = messages.makeNotificationLock()
        let acquired = await lock.acquireForNotification()
        guard acquired || !Task.isCancelled else { return }
        defer { lock.release() }
        // Ownership waited: the extension may have announced it meanwhile, or the app come to the foreground.
        guard !isAppActive, remoteAlertDrains == 0,
              let current = await Self.owedReaction(notice, messages: messages)
        else { return }
        let copy = NotificationPayload.reactionCopy(for: current)
        let posted = await notifier.notify(
            title: copy.title, preview: copy.body, messageID: notice.messageID, silent: false
        )
        guard posted else { return }
        await Task.detached { try? messages.markReactionNotified(notice) }.value
    }

    /// The stored notification for `notice` while it is still owed, read off the main actor.
    private nonisolated static func owedReaction(
        _ notice: ReactionNotice,
        messages: MessageStore
    ) async -> ReactionNotification? {
        await Task.detached {
            guard let notification = try? messages.reactionNotification(for: notice), !notification.alreadyNotified
            else { return nil }
            return notification
        }.value
    }

    /// One shown-at-most-once key per reaction (a replaced emoji is a new one).
    nonisolated static func reactionEventID(_ notice: ReactionNotice) -> String {
        "reaction:\(notice.messageID.lowercased()):\(notice.reactorAci):\(notice.reactedAt)"
    }

    /// The banner's display-only metadata: the reactor's name as the title, the reaction copy as its body.
    nonisolated static func bannerMessage(_ notification: ReactionNotification) -> InAppBannerMessage {
        InAppBannerMessage(
            messageID: notification.notice.messageID,
            conversationID: notification.conversationID,
            title: notification.title,
            avatar: notification.avatar,
            preview: NotificationPayload.reactionCopy(for: notification).body,
            isMuted: notification.isMuted,
            extensionNotified: notification.alreadyNotified,
            isReaction: true,
            screenshotsAllowed: notification.peerScreenshotsAllowed
        )
    }
}
