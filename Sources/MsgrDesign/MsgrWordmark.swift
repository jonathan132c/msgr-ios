import SwiftUI

/// The msgr wordmark: the lowercase name in `MsgrFont.displayBold` at `MsgrMetric.wordmarkSize`, in `MsgrColor.text`.
/// Shared by the app-lock screen and the app-switcher shield (MSGR-4.8-IOS) so both read as the same brand mark. The
/// design exports no logo artwork, so this is the type-only mark; never the Signal name or branding.
public struct MsgrWordmark: View {
    public init() {}

    public var body: some View {
        Text("msgr")
            .font(MsgrFont.scaled(MsgrFont.displayBold, size: MsgrMetric.wordmarkSize))
            .foregroundStyle(MsgrColor.text)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("msgr-wordmark")
    }
}
