#if DEBUG
    import Foundation
    import SwiftUI

    /// DEBUG UI-test launches with `-msgr-ui-test-appearance-probe` only (MSGR-25.4-IOS): an invisible 8 pt element
    /// at the shell root whose accessibility value is the color scheme the app actually resolved ("light" / "dark"),
    /// read from the environment below the root's preferred color scheme. AppearanceUITests wait on it (never a fixed
    /// sleep) to see the theme follow the simulator's appearance, at launch and live. Never in Release.
    struct UITestAppearanceProbeView: View {
        static let identifier = "ui-test-appearance"
        static let argument = "-msgr-ui-test-appearance-probe"

        @Environment(\.colorScheme) private var colorScheme

        static func isRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            UITestLaunchMode.isActive(arguments: arguments) && arguments.contains(argument)
        }

        static func label(for scheme: ColorScheme) -> String {
            scheme == .dark ? "dark" : "light"
        }

        var body: some View {
            Color.clear
                .frame(width: 8, height: 8)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("Appearance")
                .accessibilityValue(Self.label(for: colorScheme))
                .accessibilityIdentifier(Self.identifier)
        }
    }
#endif
