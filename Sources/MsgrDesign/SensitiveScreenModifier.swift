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

/// Whether a view tree holds a sensitive bar (`msgrSensitiveBar()`), published up the tree so a test can observe the
/// registration where SwiftUI publishes it.
public struct MsgrSensitiveBarKey: PreferenceKey {
    public static let defaultValue = false

    public static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

public extension View {
    /// Protects a bar that sits OUTSIDE every sensitive screen (MSGR-8.6-IOS's active-call banner above the tabs) the
    /// way `msgrSensitiveScreen(_:)` protects a screen: the bar is hosted in a `SecureContainer` enabled while the
    /// environment's `msgrBlockScreenshots` is on, so a screenshot or recording shows black where it is. Unlike a
    /// screen it keeps its own size in a stack — the container is sized to the bar (`SecureContainer`'s
    /// `sizedToContent`), so it covers exactly the bar's frame and the bar is built once (MSGR-11.46-IOS: a hidden
    /// sizing copy used to run the banner's 1 Hz timeline twice) — and it publishes `MsgrSensitiveBarKey`, not a
    /// `SensitiveScreen`, so it never stands in for the screen around it.
    func msgrSensitiveBar() -> some View {
        SensitiveBarHost(content: self)
            .preference(key: MsgrSensitiveBarKey.self, value: true)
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

/// Hosts the bar ONCE in a secure container sized to it, so the container's representable never claims the free space
/// of the stack it sits in (MSGR-11.46-IOS: no hidden sizing copy, so no second copy of the bar's timeline).
private struct SensitiveBarHost<Content: View>: View {
    let content: Content
    @Environment(\.msgrBlockScreenshots) private var blockScreenshots

    var body: some View {
        SecureContainer(enabled: blockScreenshots, sizedToContent: true) {
            content
        }
    }
}
