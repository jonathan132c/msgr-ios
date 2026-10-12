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
    /// Registers this view as the sensitive `screen` (the chat list, a conversation, the username QR, device linking,
    /// the recovery key) and protects it: it publishes `MsgrSensitiveScreenKey` up the view tree (it sets no
    /// accessibility identifier, so the screen keeps its own) and hosts the view in a `SecureContainer` that is enabled
    /// while the environment's `msgrBlockScreenshots` (the persisted Block screenshots preference, MSGR-4.8-IOS) is
    /// on — so a screenshot or recording shows black where the screen is, and a recording in progress shows the shield.
    ///
    /// The view is hosted in its own UIKit hosting controller, so apply this to the screen's whole body and keep
    /// lifecycle modifiers (`onAppear`, `onChange(of: scenePhase)`) outside it.
    func msgrSensitiveScreen(_ screen: SensitiveScreen) -> some View {
        SensitiveScreenHost(content: self)
            .preference(key: MsgrSensitiveScreenKey.self, value: screen)
    }
}

/// Reads the Block screenshots preference and wraps the screen in the secure container accordingly.
private struct SensitiveScreenHost<Content: View>: View {
    let content: Content
    @Environment(\.msgrBlockScreenshots) private var blockScreenshots

    var body: some View {
        SecureContainer(enabled: blockScreenshots) {
            content
        }
    }
}
