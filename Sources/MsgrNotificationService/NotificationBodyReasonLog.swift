import Foundation
import os

/// MSGR-4.32-IOS: the extension's ONLY logging call. It writes a `NotificationBodyReason.logMessage` — fixed reason
/// tokens and an error type name, nothing else — in the extension's own subsystem and category, public so a device
/// run's reason is readable in Console.app (docs/manual-tests.md's MSGR-4.32-IOS section).
///
/// The rest of the extension stays logging-free: `.swiftlint.yml` exempts only this file from
/// `no_logging_in_notification_service`, and `notification_reason_log_only` refuses any other interpolation here.
public enum NotificationBodyReasonLog {
    /// The extension's bundle id (project.yml's `NotificationService` target).
    public static let subsystem = "com.jonathanecole.msgr.NotificationService"
    public static let category = "notification-body"

    private static let logger = Logger(subsystem: subsystem, category: category)

    /// The production recorder `NotificationServiceEnvironment.production` installs.
    public static func record(_ reason: NotificationBodyReason) {
        logger.notice("\(reason.logMessage, privacy: .public)")
    }
}
