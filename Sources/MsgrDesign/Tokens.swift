import SwiftUI

/// The msgr palette. Hex values are the design source of truth; nothing outside this file spells a color.
public enum MsgrColor {
    public static let background = Color(hex: 0x0F1315)
    public static let surface = Color(hex: 0x171C1F)
    public static let surface2 = Color(hex: 0x1F262A)
    public static let border = Color(hex: 0x2A3338)
    public static let text = Color(hex: 0xEEF1EC)
    public static let muted = Color(hex: 0x9BA7A6)
    public static let accent = Color(hex: 0xC8F169)
    public static let onAccent = Color(hex: 0x111A00)
    public static let warn = Color(hex: 0xFFB199)
}

/// Font family names. The files ship with the app target later; until then SwiftUI falls back to the system face.
public enum MsgrFont {
    public static let display = "Bricolage Grotesque"
    public static let body = "Hanken Grotesk"
    public static let mono = "JetBrains Mono"
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
