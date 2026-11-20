import MsgrCore
import OSLog

/// The protocol and storage layers cannot log. This shell boundary accepts only a content-free reason enum.
enum StoryDiscardReporter {
    private static let logger = Logger(subsystem: "com.jonathanecole.msgr", category: "stories")

    static func report(_ reason: StoryDiscardReason) {
        report(reason) { line in logger.notice("\(line, privacy: .public)") }
    }

    static func report(_ reason: StoryDiscardReason, write: (String) -> Void) {
        write("Story discarded: \(reason.rawValue)")
    }
}
