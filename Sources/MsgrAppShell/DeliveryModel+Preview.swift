import Foundation
import MsgrNotificationService

/// MSGR-4.10-IOS: the notification-preview decision of `DeliveryModel.newText`. The body is the message's locally
/// decrypted text (`MessageStore.notificationPreview`: an incoming text row, no attachments, non-blank) ONLY while
/// "Show message text" is stored ON and the app lock does not require authentication, both decided at post time.
/// Fails CLOSED: an unreadable setting is off; with no `appLock` controller (a background push launch, before any
/// scene) the stored App lock flag decides — a cold launch with the lock enabled always starts locked
/// (`AppLockController`'s invariant; if that ever changes, this mapping must too) — and an unreadable flag hides the
/// text. The push itself stays content-free; the title and the tap route are unchanged.
extension DeliveryModel {
    /// What the preview decision needs from the database, read off the main actor: the stored setting, the stored App
    /// lock flag (nil when unreadable) and — only while the setting is ON — the message's displayable text.
    struct PreviewCandidate: Equatable, Sendable {
        let previewsOn: Bool
        let storedAppLock: Bool?
        let text: String?
    }

    /// Reads the preview inputs on a detached task: every one is a synchronous database read that can wait behind an
    /// envelope's write. An unreadable setting is OFF (and then the text is not even read).
    nonisolated static func previewCandidate(
        messageID: String,
        previewsOn: @escaping @Sendable () -> Bool?,
        storedAppLock: @escaping @Sendable () -> Bool?,
        lookup: @escaping @Sendable (String) -> String?
    ) async -> PreviewCandidate {
        await Task.detached {
            let isOn = previewsOn() == true
            return PreviewCandidate(
                previewsOn: isOn,
                storedAppLock: storedAppLock(),
                text: isOn ? lookup(messageID) : nil
            )
        }.value
    }

    /// Whether `candidate.text` may be the body, decided on the main actor at post time: the setting is on, there is
    /// text, and the app lock does not require authentication — the shell's live controller when there is one, else
    /// the stored flag (a cold launch with the lock enabled starts locked), an unreadable flag counting as locked.
    /// MSGR-4.21-IOS: the decision itself is `NotificationPreviewGate`, the one copy the Notification Service Extension
    /// applies too (there with the stored flag only, as here without a controller).
    func previewAllowed(_ candidate: PreviewCandidate) -> Bool {
        NotificationPreviewGate.allows(
            previewsOn: candidate.previewsOn,
            text: candidate.text,
            requiresAuthentication: appLock.map(\.requiresAuthentication) ?? candidate.storedAppLock
        )
    }
}
