import SwiftUI

/// An opaque `MsgrColor.background` that fills the whole screen (safe areas included) with the wordmark centred: what
/// the app shows instead of its content — behind the app-lock screen, on the app-switcher shield, and over a sensitive
/// screen while it is being recorded (MSGR-4.8-IOS). Opaque on purpose: nothing beneath it may show through.
public struct MsgrShieldView: View {
    public init() {}

    public var body: some View {
        ZStack {
            MsgrColor.background
                .ignoresSafeArea()
            MsgrWordmark()
        }
    }
}
