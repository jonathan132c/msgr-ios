import MsgrCore
import MsgrDesign
import SwiftUI

/// Every visual value the review-and-send screen draws with (MSGR-31.14-IOS, design/msgr/CameraSend.dc.html), mapped
/// to MsgrDesign tokens only — `MsgrColor.camera*` / the shared palette and `MsgrMetric.cameraSend*`. No literal colour
/// or size is spelled here; CameraSendStyleTests pins the values the artboard names. The top row reuses `CameraStyle`'s
/// chips (the same 44 pt, radius 15 buttons as the camera).
public enum CameraSendStyle {
    // MARK: Capture and options row

    public static let captureCornerRadius = MsgrMetric.cameraSendCaptureCornerRadius
    public static let optionsGap = MsgrMetric.cameraSendOptionsGap
    public static let fieldHeight = MsgrMetric.cameraSendFieldHeight
    public static let fieldCornerRadius = MsgrMetric.cameraSendFieldCornerRadius
    public static let fieldPadding = MsgrMetric.cameraSendFieldPadding
    public static let fieldFill = MsgrColor.cameraSendMessageField
    public static let fieldInk = MsgrColor.cameraSendMessageInk

    // MARK: View once (MSGR-31.15-IOS)

    /// The options row's gap between the field and the View once option (`gap: 8px`).
    public static let optionsRowGap = MsgrMetric.cameraSendOptionsRowGap
    /// The View once option: a 44 pt circle (`border-radius: 22px`).
    public static let onceSize = MsgrMetric.cameraSendOnceSize
    public static let onceCornerRadius = MsgrMetric.cameraSendOnceCornerRadius

    /// The option's fill (`onPill(on).bg`): white (`rgba(255,255,255,.95)`) when on, the camera's dark chip
    /// (`rgba(0,0,0,.42)`) when off — the MSGR-31.2-IOS camera pill tokens.
    public static func onceFill(on: Bool) -> Color {
        on ? MsgrColor.cameraPillSelected : MsgrColor.cameraChip
    }

    /// The option's ink (`onPill(on).ink`): dark (`#0F1315`) when on, white when off.
    public static func onceInk(on: Bool) -> Color {
        on ? MsgrColor.cameraPillSelectedInk : MsgrColor.cameraInk
    }

    /// My story's row opacity: 0.45 while View once makes it unavailable, 1 otherwise.
    public static func rowOpacity(available: Bool) -> CGFloat {
        available ? 1 : MsgrMetric.cameraSendDisabledRowOpacity
    }

    /// The option's "1" (JetBrains Mono 700, 14 pt), fixed inside its 44 pt circle like the camera's pills.
    ///
    /// Deliberately the Medium (500) face with a bold weight, not a true 700 face (the MSGR-31.15-IOS review nit,
    /// declined in MSGR-11.225-IOS): the artboard asks for `font: 700 14px 'JetBrains Mono'`
    /// (`MsgrMetric.cameraSendOnceTextSize`), but the app bundles only App/Fonts/JetBrainsMono-Medium.ttf
    /// (project.yml `UIAppFonts`; `MsgrFont` declares `monoMedium` only, pinned by BundledFontTests). Shipping
    /// the Bold face is an asset addition outside this fast follow: the licensed OFL JetBrainsMono-Bold.ttf in
    /// App/Fonts, its `UIAppFonts` entry, a `MsgrFont.monoBold` name and a BundledFontTests pin. Until it ships,
    /// `.weight(.bold)` keeps SwiftUI's synthesized bold as the closest rendering of the 700 artboard.
    static var onceFont: Font {
        .custom(MsgrFont.monoMedium, fixedSize: MsgrMetric.cameraSendOnceTextSize).weight(.bold)
    }

    // MARK: HD (MSGR-31.6-IOS)

    /// The HD option: a 44 pt capsule (`height: 44px; padding: 0 12px; border-radius: 22px`).
    public static let hdHeight = MsgrMetric.cameraSendHDHeight
    public static let hdPadding = MsgrMetric.cameraSendHDPadding
    public static let hdCornerRadius = MsgrMetric.cameraSendHDCornerRadius
    /// The capsule's narrowest width: the two-letter label plus its padding comes to about 41 pt, so the tap target is
    /// held at the 44 pt minimum on both axes.
    public static let hdMinWidth = MsgrMetric.minHitTarget

    /// The option's fill (`hdBg`, the same `onPill(on)` as View once): white when on, the dark chip when off.
    public static func hdFill(on: Bool) -> Color {
        on ? MsgrColor.cameraPillSelected : MsgrColor.cameraChip
    }

    /// The option's ink (`hdInk`): dark when on, white when off.
    public static func hdInk(on: Bool) -> Color {
        on ? MsgrColor.cameraPillSelectedInk : MsgrColor.cameraInk
    }

    /// The option's "HD" (Hanken Grotesk 700, 12 pt), fixed inside its 44 pt capsule like View once's "1".
    static var hdFont: Font {
        .custom(MsgrFont.bodySemiBold, fixedSize: MsgrMetric.cameraSendHDTextSize).weight(.bold)
    }

    // MARK: Edit toolbar (MSGR-31.16-IOS)

    /// The toolbar top right (`gap: 6px`) and each tool's 44 pt button (`border-radius: 15px`).
    public static let editGap = MsgrMetric.cameraSendEditGap
    public static let editButtonSize = MsgrMetric.cameraSendEditButtonSize
    public static let editCornerRadius = MsgrMetric.cameraSendEditCornerRadius

    /// A tool's fill (`t.bg`, the artboard's `onPill(on)`): white when active, the dark chip otherwise.
    public static func toolFill(active: Bool) -> Color {
        active ? MsgrColor.cameraPillSelected : MsgrColor.cameraChip
    }

    /// A tool's ink (`t.ink`): dark when active, white otherwise.
    public static func toolInk(active: Bool) -> Color {
        active ? MsgrColor.cameraPillSelectedInk : MsgrColor.cameraInk
    }

    /// A tool's glyph (Bricolage Grotesque 700, 15 pt), fixed inside its 44 pt button like the options row's.
    static var toolFont: Font {
        .custom(MsgrFont.displayBold, fixedSize: MsgrMetric.cameraSendEditGlyphTextSize)
    }

    /// The active tool's panel under the top row and its 44 pt pills (the HD capsule's values; white when picked).
    public static let editPanelTop = MsgrMetric.cameraSendEditPanelTop
    public static let editPillHeight = MsgrMetric.cameraSendEditPillHeight
    public static let editPillPadding = MsgrMetric.cameraSendEditPillPadding
    public static let editPillCornerRadius = MsgrMetric.cameraSendEditPillCornerRadius
    public static let editPillMinWidth = MsgrMetric.minHitTarget

    static var editPillFont: Font {
        .custom(MsgrFont.bodySemiBold, fixedSize: MsgrMetric.cameraSendEditPillTextSize).weight(.bold)
    }

    /// The crop frame while Crop and rotate is active: a white outline over the photo, the rest veiled by the chip.
    public static let cropFrameStroke = MsgrColor.cameraInk
    public static let cropFrameWidth = MsgrMetric.cameraSendEditCropStrokeWidth
    public static let cropVeil = MsgrColor.cameraChip

    // MARK: Draw (MSGR-31.17-IOS)

    /// A pen width's line on the screen (`MsgrMetric.cameraSendDrawPenWidth*`: 4 / 8 / 14 pt).
    public static func penWidth(_ width: CameraPenWidth) -> CGFloat {
        switch width {
        case .thin: MsgrMetric.cameraSendDrawPenWidthThin
        case .medium: MsgrMetric.cameraSendDrawPenWidthMedium
        case .thick: MsgrMetric.cameraSendDrawPenWidthThick
        }
    }

    /// A pen colour's ink token.
    public static func penInk(_ color: CameraPenColor) -> MsgrCameraPenInk {
        switch color {
        case .white: .white
        case .inkBlue: .inkBlue
        case .inkPurple: .inkPurple
        case .warn1: .warn1
        case .tintGreen: .tintGreen
        }
    }

    /// A pen colour as drawn on the screen (the swatch, the live stroke).
    public static func penColor(_ color: CameraPenColor) -> Color {
        penInk(color).color
    }

    /// A pen colour as the flattener draws it: the same hex as raw sRGB, safe off the main actor.
    public static func penCGColor(_ color: CameraPenColor) -> CGColor {
        penInk(color).cgColor
    }

    /// The Draw panel: its row gap, each swatch's 44 pt target, dot and the ring around the picked one (white, the
    /// selected pill's fill).
    public static let drawPanelRowGap = MsgrMetric.cameraSendDrawPanelRowGap
    public static let swatchSize = MsgrMetric.cameraSendDrawSwatchSize
    public static let swatchDot = MsgrMetric.cameraSendDrawSwatchDot
    public static let swatchRing = MsgrMetric.cameraSendDrawSwatchRing
    public static let swatchRingWidth = MsgrMetric.cameraSendDrawSwatchRingWidth
    public static let swatchRingInk = MsgrColor.cameraPillSelected

    /// Undo stroke's opacity: dimmed (the unavailable row's 0.45) while there is no stroke to undo.
    public static func undoOpacity(enabled: Bool) -> CGFloat {
        enabled ? 1 : MsgrMetric.cameraSendDisabledRowOpacity
    }

    // MARK: Add text (MSGR-31.18-IOS)

    /// A text item's ink: the camera's white (the story composer's white canvas text). The CoreGraphics colour is what
    /// the flattener and the clip burner draw with — the same token, resolved.
    public static let textInk = MsgrColor.cameraInk

    static var textInkCG: CGColor {
        MsgrColor.cameraInk.resolve(in: EnvironmentValues()).cgColor
    }

    /// A text item's face at `size` points (Bricolage Grotesque 700, `MsgrFont.displayBold`): fixed, because its size
    /// is the item's share of the picture (`CameraTextLayout`), never Dynamic Type.
    static func textFont(size: CGFloat) -> Font {
        .custom(MsgrFont.displayBold, fixedSize: size)
    }

    /// A placed text item's smallest touch target on each axis (MSGR-11.260-IOS): the text itself can be far smaller
    /// (scale 0.5 on a short photo), so its frame is raised to the 44 pt minimum.
    public static let textItemMinTarget = MsgrMetric.minHitTarget

    // MARK: Blur faces (MSGR-31.8-IOS)

    /// A blur area's dashed outline: colour, line width, dash and gap lengths, and how far it sits outside the area.
    public static let blurOutline = MsgrColor.cameraBlurOutline
    public static let blurOutlineWidth = MsgrMetric.cameraSendBlurOutlineWidth
    public static let blurOutlineDash = [MsgrMetric.cameraSendBlurDash, MsgrMetric.cameraSendBlurDashGap]
    public static let blurOutlineOffset = MsgrMetric.cameraSendBlurOutlineOffset
    /// An area's smallest touch target on each axis: the area itself can be far smaller (a thumbnail face), so its
    /// frame is raised to the 44 pt minimum.
    public static let blurItemMinTarget = MsgrMetric.minHitTarget
    /// The detection status line over the photo (`camera-edit-blur-status`): the edit pill's type and padding on the
    /// camera's dark chip with its white ink, like the tools beside it.
    public static let blurStatusFill = MsgrColor.cameraChip
    public static let blurStatusInk = MsgrColor.cameraInk

    // MARK: Sheet

    public static let sheetHeight = MsgrMetric.cameraSendSheetHeight
    public static let sheetMaxFraction = MsgrMetric.cameraSendSheetMaxFraction
    public static let sheetCornerRadius = MsgrMetric.cameraSendSheetCornerRadius
    public static let sheetTopPadding = MsgrMetric.cameraSendSheetTopPadding
    public static let sheetSidePadding = MsgrMetric.cameraSendSheetSidePadding
    public static let sheetBottomPadding = MsgrMetric.cameraSendSheetBottomPadding
    /// The sheet (`background: var(--bg); color: var(--text)`).
    public static let sheetFill = MsgrColor.background
    public static let text = MsgrColor.text
    public static let muted = MsgrColor.muted

    public static let searchTop = MsgrMetric.cameraSendSearchTop
    /// The search field's minimum height: the shared 44 pt search field (the chat list's and Add members'), never the
    /// artboard's 40 px, so its touch area meets the 44 pt minimum (MSGR-11.223-IOS).
    public static let searchHeight = MsgrMetric.searchFieldHeight
    public static let searchCornerRadius = MsgrMetric.cameraSendSearchCornerRadius
    public static let searchGap = MsgrMetric.cameraSendSearchGap
    public static let searchPadding = MsgrMetric.cameraSendSearchPadding
    public static let searchIconSize = MsgrMetric.cameraSendSearchIconSize
    /// The search field (`background: var(--surface)`).
    public static let searchFill = MsgrColor.surface

    // MARK: Rows

    public static let listTop = MsgrMetric.cameraSendListTop
    public static let rowHeight = MsgrMetric.cameraSendRowHeight
    public static let rowGap = MsgrMetric.cameraSendRowGap
    public static let rowPadding = MsgrMetric.cameraSendRowPadding
    public static let avatarSize = MsgrMetric.cameraSendAvatarSize
    public static let avatarCornerRadius = MsgrMetric.cameraSendAvatarCornerRadius
    public static let checkboxSize = MsgrMetric.cameraSendCheckboxSize
    public static let checkboxBorderWidth = MsgrMetric.cameraSendCheckboxBorderWidth
    public static let checkSize = MsgrMetric.cameraSendCheckSize
    /// An unchecked box's outline (`border: 2px solid var(--line-strong)`): the artboard's `line-strong`, which the
    /// repo maps to `timerInactiveRing` (as Add members' unchecked ring and the story styles do).
    public static let checkboxRing = MsgrColor.timerInactiveRing
    /// A checked box (`background: var(--accent-fade)`) and its check (`color: var(--on-accent)`).
    public static let checkboxFill = MsgrColor.accentFade
    public static let checkInk = MsgrColor.onAccent

    /// My story's tile (`var(--tint-green)` under `var(--accent)`), the first avatar tint.
    public static var myStoryTint: MsgrAvatarTint {
        MsgrColor.avatarTints[0]
    }

    /// A chat's tile: the tint the chat list draws it in (`AvatarMonogram.tintIndex`, the chat row's rule), so the
    /// same chat keeps its tint across screens.
    public static func tint(for id: String) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[AvatarMonogram.tintIndex(for: id, count: tints.count)]
    }

    // MARK: Recipients error (MSGR-11.223-IOS)

    /// The Retry button beside "Couldn't load your chats.": at least the 44 pt minimum hit target, both ways.
    public static let retryMinSize = MsgrMetric.minHitTarget
    /// Retry's label (`var(--accent)`, like the story composer's groups Retry).
    public static let retryInk = MsgrColor.accent

    // MARK: Send button

    public static let buttonHeight = MsgrMetric.cameraSendButtonHeight
    public static let buttonCornerRadius = MsgrMetric.cameraSendButtonCornerRadius
    public static let buttonGap = MsgrMetric.cameraSendButtonGap
    public static let buttonIconSize = MsgrMetric.cameraSendButtonIconSize

    /// Send's fill: the accent fade with somebody picked, `raised` otherwise (`sendBg`).
    public static func sendFill(enabled: Bool) -> MsgrAccentFill {
        enabled ? .fade(MsgrColor.accentFade) : .flat(MsgrColor.raised)
    }

    /// Send's ink: `on-accent` with somebody picked, `muted` otherwise (`sendInk`).
    public static func sendInk(enabled: Bool) -> Color {
        enabled ? MsgrColor.onAccent : MsgrColor.muted
    }

    // MARK: Type (every sheet text scales with Dynamic Type)

    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: MsgrMetric.cameraSendTitleTextSize)
    }

    static var noteFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.cameraSendNoteTextSize)
    }

    static var searchFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.cameraSendSearchTextSize)
    }

    static var rowNameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.cameraSendRowNameTextSize)
    }

    static var rowSubtitleFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.cameraSendRowSubtitleTextSize)
    }

    static var avatarFont: Font {
        .custom(MsgrFont.bodySemiBold, fixedSize: MsgrMetric.cameraSendAvatarTextSize)
    }

    static var buttonFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.cameraSendButtonTextSize)
    }

    static var fieldFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.cameraSendFieldTextSize)
    }
}
