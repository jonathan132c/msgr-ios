import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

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

/// Font family names and the PostScript names of the bundled faces. The OFL files ship in the app target
/// (App/Fonts/, registered under UIAppFonts in project.yml) at exactly the weights the design uses
/// (design/msgr/Main.dc.html: Bricolage 500/700, Hanken 400/500/600, JetBrains Mono 500). Outside the app
/// bundle (macOS `swift test`, previews) the faces are absent and lookups fall back to the system face.
public enum MsgrFont {
    public static let display = "Bricolage Grotesque"
    public static let body = "Hanken Grotesk"
    public static let mono = "JetBrains Mono"

    public static let displayMedium = "BricolageGrotesque-Medium"
    public static let displayBold = "BricolageGrotesque-Bold"
    public static let bodyRegular = "HankenGrotesk-Regular"
    public static let bodyMedium = "HankenGrotesk-Medium"
    public static let bodySemiBold = "HankenGrotesk-SemiBold"
    public static let monoMedium = "JetBrainsMono-Medium"

    /// A font for `name` (a PostScript name above, or a family name) at the design's point `size`, scaled for
    /// the user's Dynamic Type setting through `UIFontMetrics` on iOS. Views using it should read
    /// `@Environment(\.dynamicTypeSize)` so they re-render when the setting changes.
    public static func scaled(_ name: String, size: CGFloat) -> Font {
        #if canImport(UIKit)
            Font(scaledUIFont(name, size: size))
        #else
            Font.custom(name, size: size)
        #endif
    }

    #if canImport(UIKit)
        /// The UIKit face behind `scaled(_:size:)`: the named face when it is registered (else the system face),
        /// passed through `UIFontMetrics.default` so it tracks Dynamic Type. `traits` defaults to the current
        /// trait collection; tests pass an explicit content size category.
        public static func scaledUIFont(
            _ name: String,
            size: CGFloat,
            compatibleWith traits: UITraitCollection? = nil
        ) -> UIFont {
            let base = UIFont(name: name, size: size)
                ?? familyFont(name, size: size)
                ?? UIFont.systemFont(ofSize: size)
            return UIFontMetrics.default.scaledFont(for: base, compatibleWith: traits)
        }

        private static func familyFont(_ family: String, size: CGFloat) -> UIFont? {
            let descriptor = UIFontDescriptor(fontAttributes: [.family: family])
            let font = UIFont(descriptor: descriptor, size: size)
            return font.familyName == family ? font : nil
        }
    #endif
}

/// Point sizes and layout metrics from the design (design/msgr/Main.dc.html), centralized here like the palette
/// so a screen never spells a magic number that a design-system token should own later.
public enum MsgrMetric {
    /// The screen title (`h1`, Bricolage 700).
    public static let titleSize: CGFloat = 32
    /// The bottom bar's tab labels (Hanken; 600 when selected).
    public static let tabLabelSize: CGFloat = 12
    /// Body copy.
    public static let bodySize: CGFloat = 15
    /// The minimum height and width of anything tappable.
    public static let minHitTarget: CGFloat = 44
    /// Horizontal inset of screen content.
    public static let screenPadding: CGFloat = 20
    /// Height of the title row.
    public static let headerHeight: CGFloat = 48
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
