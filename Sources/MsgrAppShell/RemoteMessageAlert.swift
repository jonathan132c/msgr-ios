import Foundation

/// The relay's generic alert contains no sender, message identifier, plaintext or key material.
enum RemoteMessageAlert {
    static let marker = "msgr.remote-alert"

    /// Require both the versioned marker and an OS alert; silent/control pushes still use local notifications.
    static func isPresent(in userInfo: [AnyHashable: Any]) -> Bool {
        guard userInfo[marker] as? Bool == true,
              let aps = userInfo["aps"] as? [String: Any]
        else { return false }
        return aps["alert"] != nil
    }
}

/// Parsed before crossing onto the main actor; notification dictionaries are not Sendable.
enum MessageNotificationTap: Sendable {
    case message(String)
    case inbox

    init?(userInfo: [AnyHashable: Any]) {
        if let messageID = userInfo["msgr.local-message-id"] as? String {
            self = .message(messageID)
        } else if RemoteMessageAlert.isPresent(in: userInfo) {
            self = .inbox
        } else {
            return nil
        }
    }
}
