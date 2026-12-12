import MsgrSettingsFeature

extension AccountMode {
    /// MSGR-32.15-IOS: the Settings screens' view of the account mode (`MsgrSettingsFeature` sits below this module
    /// and cannot see `AccountMode`). It maps the mode only: it never reads the device idiom (`AccountMode.swift`
    /// stays the one allow-listed reader) and never a size class, so an iPhone Duo at regular width is `.phone`.
    var settingsMode: SettingsAccountMode {
        switch self {
        case .phone: .phone
        case .pad: .linkedDevice
        }
    }
}

@MainActor
extension SettingsAccountMode {
    /// This device's mode: `AccountMode.current` (the one idiom reader) mapped. The shell passes it explicitly to
    /// `makePrivacySettings(mode:)`; no Settings API defaults to it.
    static var current: SettingsAccountMode {
        AccountMode.current.settingsMode
    }
}
