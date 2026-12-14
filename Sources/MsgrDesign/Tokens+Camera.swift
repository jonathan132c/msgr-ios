import SwiftUI

/// The camera's colours (MSGR-31.2-IOS, design/msgr/Camera.dc.html `.cam`, `.cam .chip`, `.cam .scene` and the inline
/// styles of the Camera artboard). Like the call screen and the story viewer the camera is a DARK stage in both
/// appearances (`.cam{background:#000;color:#fff}`), so every value here is appearance-independent.
public extension MsgrColor {
    /// The camera's backdrop and control area (`.cam` `background: #000`).
    static let cameraBackground = Color(hex: 0x000000)
    /// The camera's ink: icons, the status text, the shutter ring (`.cam` `color: #fff`, `border: 4px solid #fff`).
    static let cameraInk = Color(hex: 0xFFFFFF)
    /// The translucent dark chip under every top-row button, the status line, the zoom pills and Flip
    /// (`.cam .chip` `background: rgba(0,0,0,.42)`, drawn over a 12 pt blur).
    static let cameraChip = Color(hex: 0x000000).opacity(0.42)
    /// A selected zoom / mode pill's fill (`pill(on)` `rgba(255,255,255,.95)`).
    static let cameraPillSelected = Color(hex: 0xFFFFFF).opacity(0.95)
    /// A selected pill's dark ink (`pill(on)` `ink: '#0F1315'`).
    static let cameraPillSelectedInk = Color(hex: 0x0F1315)
    /// The 78 pt focus square's outline (`border: 1.5px solid rgba(255,255,255,.85)`).
    static let cameraFocusRing = Color(hex: 0xFFFFFF).opacity(0.85)
    /// The rule-of-thirds grid lines (`linear-gradient(rgba(255,255,255,.18) 1px, transparent 1px)`).
    static let cameraGridLine = Color(hex: 0xFFFFFF).opacity(0.18)
    /// The hint under the shutter ("Tap for a photo, hold for video", `color: rgba(255,255,255,.62)`).
    static let cameraHint = Color(hex: 0xFFFFFF).opacity(0.62)
    /// The photo picker's outline (`border: 2px solid rgba(255,255,255,.7)`).
    static let cameraPickerBorder = Color(hex: 0xFFFFFF).opacity(0.7)
    /// The photo picker's fill, top-leading → bottom-trailing (`linear-gradient(135deg,#6b7a73,#2e3a3f)`).
    static let cameraPickerFill = MsgrAccentFade(start: Color(hex: 0x6B7A73), end: Color(hex: 0x2E3A3F))
    /// The viewfinder's scene behind the live preview (`.cam .scene` `radial-gradient(… #5b6b74 0%, #2c363c 45%,
    /// #12171a 100%)`): what a fixture capture device draws, and what shows for the instant before the first frame.
    /// Located stops, so the middle one sits at the artboard's 45 % (MSGR-11.216-IOS: evenly spread colours put it at
    /// 50 %).
    static let cameraSceneStops: [Gradient.Stop] = [
        Gradient.Stop(color: Color(hex: 0x5B6B74), location: 0),
        Gradient.Stop(color: Color(hex: 0x2C363C), location: 0.45),
        Gradient.Stop(color: Color(hex: 0x12171A), location: 1),
    ]
    /// The front camera's full-screen screen flash (MSGR-31.2-IOS: "a full-screen white screen flash").
    static let cameraScreenFlash = Color(hex: 0xFFFFFF)

    // MARK: Review and send (MSGR-31.14-IOS, design/msgr/CameraSend.dc.html)

    /// The "Add a message…" field's fill over the capture (`background: rgba(0,0,0,.45)`).
    static let cameraSendMessageField = Color(hex: 0x000000).opacity(0.45)
    /// The message field's placeholder and typed text (`color: rgba(255,255,255,.7)`).
    static let cameraSendMessageInk = Color(hex: 0xFFFFFF).opacity(0.7)
    /// MSGR-31.4-IOS: Video mode's shutter fill (`innerBg: 'var(--warn-fade)'`, #DE2D35 → #B01820) — the shared
    /// `warnFade`, no new hex.
    static let cameraVideoShutterFill = MsgrColor.warnFade
    /// The status line's recording dot (`background: var(--warn-1)`).
    static let cameraRecordingDot = MsgrColor.warn1
    /// MSGR-31.8-IOS: a blur area's dashed outline over the picture (`outline: 1.5px dashed rgba(255,255,255,.7)`).
    static let cameraBlurOutline = Color(hex: 0xFFFFFF).opacity(0.7)
}

/// The review's Draw pen inks (MSGR-31.17-IOS, design/msgr/CameraSend.dc.html): white and the palette's `--ink-blue`,
/// `--ink-purple`, `--warn-1` and `--tint-green`. The camera is a dark stage in both appearances, so each ink is the
/// artboard's dark `:root` value, ONE sRGB hex, never re-resolved by the appearance. `cgColor` spells the same hex as
/// raw sRGB components, so the off-main flattener draws a stroke without ever resolving a SwiftUI colour.
public enum MsgrCameraPenInk: String, CaseIterable, Sendable {
    case white
    case inkBlue
    case inkPurple
    case warn1
    case tintGreen

    /// The ink's `0xRRGGBB` (white `#FFFFFF`, `--ink-blue` `#9BD3F5`, `--ink-purple` `#D8B4F5`, `--warn-1` `#DE2D35` —
    /// `MsgrColor.warn1`'s value — and `--tint-green` `#2B3A1C`).
    public var hex: UInt32 {
        switch self {
        case .white: 0xFFFFFF
        case .inkBlue: 0x9BD3F5
        case .inkPurple: 0xD8B4F5
        case .warn1: 0xDE2D35
        case .tintGreen: 0x2B3A1C
        }
    }

    /// The ink as a SwiftUI colour (the review's swatches and live stroke).
    public var color: Color {
        Color(hex: hex)
    }

    /// The ink as an sRGB CoreGraphics colour (the flattener's stroke), the same hex as `color`.
    public var cgColor: CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
