import SwiftUI

/// MSGR-34.2-IOS: the centred day-and-time label above a message that follows a long pause
/// (TimeGapsConversation.dc.html's separator): 12 pt semibold `muted`, plain static text whose accessibility label is
/// its text (no heading trait). The identifier sits on the text itself, so its measured frame is the text's own.
struct ConversationTimeLabelView: View {
    let text: String
    let rowID: String

    var body: some View {
        Text(text)
            .font(ConversationStyle.timeLabelFont)
            .foregroundStyle(ConversationStyle.timeLabelText)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("message-time-label-\(rowID)")
            .accessibilityLabel(text)
            .frame(maxWidth: .infinity)
    }
}
