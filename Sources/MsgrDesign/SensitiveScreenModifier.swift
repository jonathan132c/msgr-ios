import MsgrCore
import SwiftUI

/// The sensitive screen a view tree belongs to, published up the tree so a container can find it.
public struct MsgrSensitiveScreenKey: PreferenceKey {
    public static let defaultValue: SensitiveScreen? = nil

    public static func reduce(value: inout SensitiveScreen?, nextValue: () -> SensitiveScreen?) {
        value = value ?? nextValue()
    }
}

public extension View {
    /// Registers this view as the sensitive `screen` (a conversation, linking, recovery): it publishes
    /// `MsgrSensitiveScreenKey` up the view tree (it sets no accessibility identifier, so the screen keeps its own).
    ///
    /// Today this ONLY registers the screen. Blocking screenshots and screen recording is MSGR-4.8-IOS's secure
    /// container, which wraps every view that carries this preference, so the conversation screen is not yet
    /// capture-protected.
    func msgrSensitiveScreen(_ screen: SensitiveScreen) -> some View {
        preference(key: MsgrSensitiveScreenKey.self, value: screen)
    }
}
