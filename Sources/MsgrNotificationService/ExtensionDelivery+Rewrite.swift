import Foundation
import MsgrStorage

/// What a run announces and how (MSGR-4.21/4.27-IOS): the gated rewrite of a stored message and its mark.
extension ExtensionDelivery {
    /// How far back a message the APP stored may still be announced by this push (MSGR-4.27-IOS): the app's wake and
    /// this extension run for the same push within seconds; the bound keeps an old row that predates the
    /// `extension_notified` marks from ever being announced again.
    public static let appStoredLookback: Duration = .seconds(600)

    /// Marks the exact message whose announcement was checked under the notification lock; no second preview read
    /// can change that selection between the notified check and mark. `.failed` when the mark cannot be written.
    static func announce(
        _ rewrite: NotificationRewrite,
        messages: MessageStore
    ) -> ExtensionOutcome {
        guard (try? messages.markExtensionNotified(messageIDs: [rewrite.messageID])) != nil
        else { return .failed }
        return .rewrite(rewrite)
    }

    /// The newest stored message decides the notification. Only when the gate could show text at all ("Show message
    /// text" on AND App lock off) does the newest one WITH text decide instead — a hidden text never moves the title
    /// and tap route to an older message. MSGR-4.32-IOS: the same reads also name the input that decided the body
    /// (`NotificationRewrite.reason`); the decision itself is still `NotificationPreviewGate`'s alone.
    static func rewrite(
        for stored: [String],
        messages: MessageStore,
        preferences: PreferencesStore
    ) -> NotificationRewrite? {
        guard let newest = stored.last else { return nil }
        // MSGR-33.10-IOS: a locked chat's message (its screenshot requirement applies while this device allows
        // screenshots; an unreadable preference counts as locked) is announced as the content-free "New message" —
        // BEFORE any preview, title or preference is read, so nothing of the chat can reach the content.
        if messages.isScreenshotLocked(messageID: newest) {
            return .locked(messageID: newest)
        }
        let previews = Result { () throws(MsgrStorageError) in try preferences.readMessagePreviews() }
        let appLock = Result { () throws(MsgrStorageError) in try preferences.read().appLock }
        let previewsOn = try? previews.get()
        let requiresAuthentication = try? appLock.get()
        var chosen = newest
        var text: String?
        var lookupError: MsgrStorageError?
        if previewsOn == true, requiresAuthentication == false {
            for id in stored.reversed() where !messages.isScreenshotLocked(messageID: id) {
                do {
                    if let candidate = try messages.notificationPreview(messageID: id) {
                        chosen = id
                        text = candidate
                        break
                    }
                } catch {
                    lookupError = lookupError ?? error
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
            messageID: chosen,
            reason: NotificationBodyReason.decided(
                previews: previews, appLock: appLock, textFound: text != nil, lookupError: lookupError
            )
        )
    }
}
