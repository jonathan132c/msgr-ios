#if DEBUG
    import MsgrChatsFeature
    import SwiftUI

    /// DEBUG UI-test typing launches only (MSGR-22.4-IOS AC4, `-msgr-ui-test-typing <scenario>`): an invisible 8 pt
    /// element whose accessibility label lists the chat rows whose typing timeline is RUNNING right now
    /// (`ChatRowTypingTimelines`: on screen, not reduced), comma-separated, or "none". ChatListTypingUITests reads
    /// it to see a row's timeline stop as the row leaves the screen. It sits over the Chats tab's navigation stack,
    /// so it stays readable while a conversation is pushed. Never in Release.
    struct UITestChatListTypingProbeView: View {
        static let identifier = "ui-test-typing-timelines"

        var body: some View {
            let running = ChatRowTypingTimelines.shared.running
            Color.clear
                .frame(width: 8, height: 8)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(running.isEmpty ? "none" : running.joined(separator: ","))
                .accessibilityIdentifier(Self.identifier)
        }
    }
#endif
