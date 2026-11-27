import SwiftUI

/// MSGR-25.4-IOS: the appearance a user may choose — follow the device (System), or always Light / Dark. The shell
/// stores the choice per device (MSGR-25.1-IOS, its `rawValue`); with nothing stored an install, fresh or upgraded, is
/// `.system`. The choice is handed to `MsgrAppearance.resolvedScheme(for:)`, the one override entry point.
public enum MsgrAppearanceChoice: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    /// The choice when none has been made: follow the device's light / dark setting.
    public static let `default`: MsgrAppearanceChoice = .system
}

/// MSGR-25.4-IOS: the ONE app-wide resolved-appearance mechanism. The shell's root applies
/// `resolvedScheme(for:)` as its preferred color scheme: nil follows the device (including live changes while the app
/// is open, because the palette tokens are adaptive), `.light` / `.dark` override it.
public enum MsgrAppearance {
    /// The color scheme the app is forced to, or nil to follow the device's system appearance.
    public static func resolvedScheme(for choice: MsgrAppearanceChoice) -> ColorScheme? {
        switch choice {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// An environment that resolves palette tokens in `scheme` (default `EnvironmentValues()` resolve LIGHT), for
    /// code that must resolve a token outside a view: interpolation, UIKit bridges, tests.
    public static func environment(_ scheme: ColorScheme) -> EnvironmentValues {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        return environment
    }
}
