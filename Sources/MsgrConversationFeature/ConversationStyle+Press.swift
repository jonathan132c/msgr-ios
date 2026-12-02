import MsgrDesign
import SwiftUI

// MARK: - Held fills on surface2 hosts (MSGR-27.1-IOS)

/// Dark `raised` equals `surface2` (and the light values are nearly the same), so `MsgrPressStyle`'s default held
/// fill would not show on a ghost control whose host is `surface2`: the blocked line (`requestFill`) and an incoming
/// bubble (`incomingFill`). Those controls pass these fills as `raised:`, mapped to MsgrDesign tokens like the rest
/// of `ConversationStyle`.
extension ConversationStyle {
    /// A held fill that differs from `surface2` and `raised` in both themes.
    static let surface2PressFill = MsgrColor.surface2PressFill

    /// The held fill of a ghost control inside a bubble: `surface2PressFill` on an incoming (`surface2`) bubble;
    /// `accentPressFill` on an outgoing one, which keeps its `onAccent` label legible in both themes (dark `raised`
    /// under dark `onAccent` was ~1.15:1).
    static func bubblePressFill(outgoing: Bool) -> Color? {
        outgoing ? MsgrColor.accentPressFill : surface2PressFill
    }
}
