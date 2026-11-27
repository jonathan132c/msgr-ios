import MsgrDesign
import SwiftUI

/// The long-press menu's quick-reaction emoji (MSGR-5.24-IOS): 1.5x the size the system palette drew them at before
/// the ticket. No literal size is spelled here.
extension ConversationStyle {
    /// The point size the palette drew a quick-reaction emoji at before MSGR-5.24-IOS.
    static let quickReactionBaseEmojiSize = MsgrMetric.quickReactionBaseEmojiSize
    /// How much larger a quick-reaction emoji draws now: 1.5x.
    static let quickReactionEmojiScale = MsgrMetric.quickReactionEmojiScale
    /// Room around the emoji when it is drawn into the label's image, so no ink is cut off.
    static let quickReactionInkInset = MsgrMetric.quickReactionInkInset
    /// How many quick-reaction emoji share one palette row, so every cell stays at least 44 pt wide.
    static let quickReactionsPerPalette = MsgrMetric.quickReactionsPerPalette

    /// The face the palette drew a quick-reaction emoji in before MSGR-5.24-IOS, scaled for Dynamic Type.
    static var quickReactionBaseFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: quickReactionBaseEmojiSize)
    }
}
