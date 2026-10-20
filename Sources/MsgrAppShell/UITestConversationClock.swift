#if DEBUG
    import Foundation
    import MsgrConversationFeature

    /// Keeps fixture dates stable while allowing the production typing timer to observe elapsed time.
    enum UITestConversationClock {
        private static let startedAt = Date()
        private static let fixtureStart = ConversationFixture.artboardNow(calendar: UITestLaunchMode.fixtureCalendar)

        static func now() -> Date {
            fixtureStart.addingTimeInterval(Date().timeIntervalSince(startedAt))
        }
    }
#endif
