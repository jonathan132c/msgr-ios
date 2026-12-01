import MsgrDesign
import SwiftUI

// MARK: - Held fills on surface2 hosts (MSGR-27.1-IOS)

/// Dark `raised` equals `surface2` (and the light values are nearly the same), so `MsgrPressStyle`'s default held
/// fill would not show on a ghost control whose host is `surface2`: the blocked line (`requestFill`) and an incoming
/// bubble (`incomingFill`). Those controls pass these fills as `raised:`, mapped to MsgrDesign tokens like the rest
/// of `ConversationStyle`.
extension ConversationStyle {
    /// A held fill that differs from `surface2` and `raised` in both themes.
    static let surface2PressFill = MsgrColor.border

    /// The held fill of a ghost control inside a bubble: `surface2PressFill` on an incoming (`surface2`) bubble; nil,
    /// the default `raised`, on an outgoing one, where it already stands out from the accent fade.
    static func bubblePressFill(outgoing: Bool) -> Color? {
        outgoing ? nil : surface2PressFill
    }
}
