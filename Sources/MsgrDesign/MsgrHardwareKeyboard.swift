import SwiftUI

public extension EnvironmentValues {
    /// Whether a hardware keyboard is attached (MSGR-32.3-IOS). The regular shell publishes it from its
    /// `HardwareKeyboardMonitor`; the default is false, so a screen nobody informs shows no keyboard hints and the
    /// compact layout is unchanged.
    @Entry var msgrHardwareKeyboardAttached = false
}

public extension View {
    /// A pointer-hover tooltip (`.help`) that, in DEBUG, also records the SAME string under `<id>-tooltip` for the
    /// hosted tests: XCUITest cannot hover, so the probe is how a test reads what the tooltip says. Release adds only
    /// the tooltip.
    func msgrTooltip(_ text: String, id: String) -> some View {
        help(text)
            .msgrTestValue("\(id)-tooltip", text)
    }
}
