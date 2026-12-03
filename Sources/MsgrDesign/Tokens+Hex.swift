import SwiftUI
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// The `0xRRGGBB` initializers the palette in Tokens.swift is spelled with. They hold no color themselves: every hex
/// value stays in Tokens.swift (kept in its own file so Tokens.swift stays within SwiftLint's file_length).
extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// MSGR-25.4-IOS: a token with a light and a dark variant, resolved by the appearance it is drawn in (the SwiftUI
    /// environment's `colorScheme`, a UIKit view's trait collection), so a live system appearance change re-resolves
    /// it without a relaunch. The dark variant is the pre-ticket dark-only palette value.
    init(lightHex: UInt32, darkHex: UInt32) {
        self.init(light: Color(hex: lightHex), dark: Color(hex: darkHex))
    }

    /// The adaptive color behind `init(lightHex:darkHex:)`, for variants that are themselves derived (an opacity, an
    /// interpolation). Both arguments must be static colors. Built on the platform's dynamic color provider, so every
    /// package keeps building (and `swift test` keeps resolving it) on macOS.
    init(light: Color, dark: Color) {
        #if canImport(UIKit)
            self.init(uiColor: UIColor { traits in
                UIColor(traits.userInterfaceStyle == .dark ? dark : light)
            })
        #elseif canImport(AppKit)
            self.init(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor(isDark ? dark : light)
            })
        #else
            self = dark
        #endif
    }
}

public extension Color {
    /// Interpolates existing palette tokens in sRGB (MSGR-21.2-IOS, MessageMotion.dc.html's fill / ink cross-fade).
    /// Like the hex conversion above, this defines no palette colour; the endpoints remain Tokens.swift's values.
    /// MSGR-25.4-IOS: the endpoints are interpolated once per appearance, so the result stays adaptive like them.
    func msgrInterpolated(to target: Color, progress: Double) -> Color {
        Color(
            light: interpolated(to: target, progress: progress, in: .light),
            dark: interpolated(to: target, progress: progress, in: .dark)
        )
    }

    private func interpolated(to target: Color, progress: Double, in scheme: ColorScheme) -> Color {
        let share = Float(min(max(progress, 0), 1))
        let environment = MsgrAppearance.environment(scheme)
        var resolved = resolve(in: environment)
        let end = target.resolve(in: environment)
        resolved.red += (end.red - resolved.red) * share
        resolved.green += (end.green - resolved.green) * share
        resolved.blue += (end.blue - resolved.blue) * share
        resolved.opacity += (end.opacity - resolved.opacity) * share
        return Color(resolved)
    }
}

#if canImport(UIKit)
    public extension MsgrColor {
        /// MSGR-25.4-IOS: the UIKit color for a palette token that UIKit re-resolves for every trait collection (a
        /// live light / dark switch included). UIKit bridges (the tab bar appearance, `UILabel` / `UITextField` text)
        /// take this instead of a one-shot `UIColor(token)`, which can flatten the token at the call's appearance.
        static func dynamicUIColor(_ color: Color) -> UIColor {
            UIColor { traits in
                let scheme: ColorScheme = traits.userInterfaceStyle == .dark ? .dark : .light
                return UIColor(Color(color.resolve(in: MsgrAppearance.environment(scheme))))
            }
        }
    }
#endif
