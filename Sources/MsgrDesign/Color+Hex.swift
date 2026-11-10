import SwiftUI

/// The `0xRRGGBB` initializer the palette in Tokens.swift is spelled with. It holds no color itself: every hex value
/// stays in Tokens.swift (kept in its own file so Tokens.swift stays within SwiftLint's file_length).
extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

public extension Color {
    /// Interpolates existing palette tokens in sRGB (MSGR-21.2-IOS, MessageMotion.dc.html's fill / ink cross-fade).
    /// Like the hex conversion above, this defines no palette colour; the endpoints remain Tokens.swift's values.
    func msgrInterpolated(to target: Color, progress: Double) -> Color {
        let share = Float(min(max(progress, 0), 1))
        let environment = EnvironmentValues()
        var resolved = resolve(in: environment)
        let end = target.resolve(in: environment)
        resolved.red += (end.red - resolved.red) * share
        resolved.green += (end.green - resolved.green) * share
        resolved.blue += (end.blue - resolved.blue) * share
        resolved.opacity += (end.opacity - resolved.opacity) * share
        return Color(resolved)
    }
}
