import Foundation
import MsgrNotificationService

/// The relay's generic alert contains no sender, message identifier, plaintext or key material. Since MSGR-4.21-IOS the
/// marker and its test are `NotificationPayload`'s — the one copy the Notification Service Extension uses too.
enum RemoteMessageAlert {
    static let marker = NotificationPayload.remoteAlertMarker

    /// Require both the versioned marker and an OS alert; silent/control pushes still use local notifications.
    static func isPresent(in userInfo: [AnyHashable: Any]) -> Bool {
        NotificationPayload.isRemoteAlert(userInfo)
    }
}

/// Parsed before crossing onto the main actor; notification dictionaries are not Sendable.
enum MessageNotificationTap: Sendable {
    case message(String)
    case inbox

    init?(userInfo: [AnyHashable: Any]) {
        if let messageID = userInfo[NotificationPayload.localMessageIDKey] as? String {
            self = .message(messageID)
        } else if RemoteMessageAlert.isPresent(in: userInfo) {
            self = .inbox
        } else {
            return nil
        }
    }
}
