import MsgrRegistration
import OSLog

/// Startup diagnostics take ONLY fixed identifiers. Never accept a credential, phone, address, key, API error or
/// arbitrary string here. This identifies a routing failure on a real device without changing credential policy.
@MainActor
enum StartupTrace {
    enum Transition: String {
        case preKeyReregisterRequired
        case reregisterRequested
    }

    private static let logger = Logger(subsystem: "com.jonathanecole.msgr", category: "startup")

    static func record(_ reason: LaunchReason) {
        logger.notice("msgr.startup.reason=\(reason.rawValue, privacy: .public)")
    }

    static func record(_ transition: Transition) {
        logger.notice("msgr.startup.transition=\(transition.rawValue, privacy: .public)")
    }
}
