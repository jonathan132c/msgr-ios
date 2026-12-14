import SwiftUI

public extension MsgrMetric {
    /// Gap between the conversation header's adjacent top-right action buttons (Disappearing messages, Video call,
    /// Voice call, More): MSGR-27.21-IOS, one third of `conversationHeaderGap`'s 8 pt, rounded (8 / 3 = 2.67 -> 3).
    static let conversationHeaderActionGap: CGFloat = 3
}
