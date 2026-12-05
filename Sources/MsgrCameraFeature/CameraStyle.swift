import MsgrDesign
import SwiftUI

/// Every visual value the camera screen draws with (design/msgr/Camera.dc.html, MSGR-31.2-IOS), mapped to MsgrDesign
/// tokens only — `MsgrColor.camera*` (Tokens+Camera.swift) and `MsgrMetric.camera*` (CameraMetrics.swift). No literal
/// colour or size is spelled here, so a design-system swap is a change to this file or to those two. `CameraStyleTests`
/// pins the values the artboard names.
public enum CameraStyle {
    // MARK: Stage (always dark, in both appearances)

    public static let background = MsgrColor.cameraBackground
    public static let ink = MsgrColor.cameraInk
    public static let sceneStops = MsgrColor.cameraSceneStops
    public static let controlAreaHeight = MsgrMetric.cameraControlAreaHeight
    public static let viewfinderCornerRadius = MsgrMetric.cameraViewfinderCornerRadius
    public static let screenFlash = MsgrColor.cameraScreenFlash
    /// Every control's hit target is at least this (the ticket's accessibility rule).
    public static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Chips

    public static let chipFill = MsgrColor.cameraChip
    public static let chipBlur = MsgrMetric.cameraChipBlur
    public static let chipCornerRadius = MsgrMetric.cameraChipCornerRadius

    // MARK: Top row

    public static let topOffset = MsgrMetric.cameraTopOffset
    public static let edgeInset = MsgrMetric.cameraEdgeInset
    public static let topGap = MsgrMetric.cameraTopGap
    public static let buttonSize = MsgrMetric.cameraButtonSize
    public static let closeIconSize = MsgrMetric.cameraCloseIconSize
    public static let toolIconSize = MsgrMetric.cameraToolIconSize
    public static let flashLeadingPadding = MsgrMetric.cameraFlashLeadingPadding
    public static let flashTrailingPadding = MsgrMetric.cameraFlashTrailingPadding
    public static let flashGap = MsgrMetric.cameraFlashGap
    public static let flashWordMinWidth = MsgrMetric.cameraFlashWordMinWidth

    // MARK: Status line

    public static let statusTop = MsgrMetric.cameraStatusTop
    public static let statusHeight = MsgrMetric.cameraStatusHeight
    public static let statusPadding = MsgrMetric.cameraStatusPadding
    public static let statusGap = MsgrMetric.cameraStatusGap
    public static let statusIconSize = MsgrMetric.cameraStatusIconSize
    /// The recording dot (8 pt, `warn-1`) and its pulse (MSGR-31.4-IOS).
    public static let recordingDot = MsgrColor.cameraRecordingDot
    public static let recordingDotSize = MsgrMetric.cameraRecordingDotSize

    /// The dot's opacity `seconds` into its pulse (`@keyframes rec`: 1 → .35 → 1 every 1.2 s, eased), or a steady 1
    /// under Reduce Motion — the dot still shows, only the pulse stops.
    public static func recordingDotOpacity(at seconds: Double, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 1 }
        let phase = seconds.truncatingRemainder(dividingBy: MsgrMetric.cameraRecordingPulsePeriod)
            / MsgrMetric.cameraRecordingPulsePeriod
        let low = MsgrMetric.cameraRecordingPulseMinOpacity
        return low + (1 - low) * (1 + cos(2 * Double.pi * phase)) / 2
    }

    // MARK: Zoom pills

    public static let zoomBottom = MsgrMetric.cameraZoomBottom
    public static let zoomPadding = MsgrMetric.cameraZoomPadding
    /// The gap between drawn pills (`gap: 4px`, the same token as the chip's padding).
    public static let zoomGap = MsgrMetric.cameraZoomPadding
    public static let zoomCornerRadius = MsgrMetric.cameraZoomCornerRadius
    public static let zoomPillMinWidth = MsgrMetric.cameraZoomPillMinWidth
    public static let zoomPillPadding = MsgrMetric.cameraZoomPillPadding
    public static let pillHeight = MsgrMetric.cameraPillHeight
    public static let pillCornerRadius = MsgrMetric.cameraPillCornerRadius
    /// The 32 pt pills keep their drawn size; each one's hit target grows to `minHitTarget` around it, and the zoom
    /// chip is drawn this far inside the taller hit row so it keeps the artboard's 40 pt (32 + 2 × 4).
    public static let zoomChipVerticalInset = (MsgrMetric.minHitTarget - MsgrMetric.cameraPillHeight) / 2
        - MsgrMetric.cameraZoomPadding
    /// How far a mode pill's hit area reaches past its drawn 32 pt on each side to make `minHitTarget` (6 pt), drawn
    /// as a content shape — never a layout frame, so the mode row keeps the artboard's 32 pt height.
    public static let pillHitOutset = (MsgrMetric.minHitTarget - MsgrMetric.cameraPillHeight) / 2
    /// How far a zoom pill's hit area reaches past its drawn 36 pt minimum width on each side to make `minHitTarget`
    /// (4 pt) — a content shape, never layout width, so the pills keep the artboard's 4 pt gap (MSGR-11.216-IOS).
    public static let zoomPillHitOutset = (MsgrMetric.minHitTarget - MsgrMetric.cameraZoomPillMinWidth) / 2

    /// The press state the camera hands the shared press fill: never pressed under Reduce Motion (the ticket turns
    /// the 1 pt press growth off there), otherwise the button's own press (nil).
    public static func pressOverride(reduceMotion: Bool) -> Bool? {
        reduceMotion ? false : nil
    }

    /// The held fill of a control with no rest fill (the shared press style's `raised`).
    public static let heldFill = MsgrColor.raised

    /// Whether the camera draws `heldFill` itself, at the control's own bounds: only under Reduce Motion (where the
    /// shared fill is held at rest, so it never grows), only for a control with no rest fill, and only while held.
    public static func showsStillHeldFill(reduceMotion: Bool, hasRestFill: Bool, pressed: Bool) -> Bool {
        reduceMotion && !hasRestFill && pressed
    }

    /// A pill's fill and ink (`pill(on)`): the selected one white with dark ink, the others clear with white ink.
    public static func pillFill(selected: Bool) -> Color {
        selected ? MsgrColor.cameraPillSelected : MsgrColor.transparent
    }

    public static func pillInk(selected: Bool) -> Color {
        selected ? MsgrColor.cameraPillSelectedInk : MsgrColor.cameraInk
    }

    // MARK: QR chip (MSGR-31.12-IOS)

    /// The QR chip: the camera's translucent dark chip with white ink (the ticket; the artboard does not draw it).
    public static let qrChipFill = MsgrColor.cameraChip
    public static let qrChipInk = MsgrColor.cameraInk
    public static let qrChipHeight = MsgrMetric.cameraQRChipHeight
    public static let qrChipCornerRadius = MsgrMetric.cameraQRChipCornerRadius
    public static let qrChipTextSize = MsgrMetric.cameraQRChipTextSize
    public static let qrChipPadding = MsgrMetric.cameraQRChipPadding
    public static let qrChipGap = MsgrMetric.cameraQRChipGap
    /// The spinner a chip shows while its tap is answered (MSGR-11.218-IOS): the chip's own ink, after its text.
    public static let qrChipProgressTint = MsgrColor.cameraInk
    /// The zoom chip's drawn height: its 32 pt pills inside 4 pt padding (40 pt).
    public static let zoomChipHeight = MsgrMetric.cameraPillHeight + 2 * MsgrMetric.cameraZoomPadding

    /// The QR chip's bottom edge above the bottom of the screen on a phone: the zoom chip's top (`zoomBottom` plus its
    /// drawn height) plus `qrChipGap`, so it sits centred ABOVE the zoom pills, never over them.
    public static let qrChipBottom = zoomBottom + zoomChipHeight + qrChipGap

    /// The same distance above the viewfinder's bottom in the tablet sheet, whose zoom hit row sits `edgeInset` up.
    public static let qrChipTabletBottom = edgeInset + zoomChipVerticalInset + zoomChipHeight + qrChipGap

    /// The QR chip's text: Hanken 600 at 13 pt, fixed inside its 44 pt chip like the other chips' words.
    static var qrChipFont: Font {
        .custom(MsgrFont.bodySemiBold, fixedSize: MsgrMetric.cameraQRChipTextSize)
    }

    // MARK: Control area

    public static let modeTop = MsgrMetric.cameraModeTop
    public static let modeGap = MsgrMetric.cameraModeGap
    public static let modePadding = MsgrMetric.cameraModePadding
    public static let modeTracking = MsgrMetric.cameraModeTracking
    public static let captureRowTop = MsgrMetric.cameraCaptureRowTop
    public static let captureRowInset = MsgrMetric.cameraCaptureRowInset
    public static let pickerSize = MsgrMetric.cameraPickerSize
    public static let pickerBorderWidth = MsgrMetric.cameraPickerBorderWidth
    public static let pickerCornerRadius = MsgrMetric.cameraPickerCornerRadius
    public static let pickerBorder = MsgrColor.cameraPickerBorder
    public static let pickerFill = MsgrColor.cameraPickerFill
    public static let shutterSize = MsgrMetric.cameraShutterSize
    public static let shutterRingWidth = MsgrMetric.cameraShutterRingWidth
    public static let shutterInnerSize = MsgrMetric.cameraShutterInnerSize
    /// The shutter's Photo-mode fill: white (`innerBg: '#fff'`).
    public static let shutterFill = MsgrColor.cameraInk

    /// The shutter's fill by mode (MSGR-31.4-IOS, `innerBg: video ? 'var(--warn-fade)' : '#fff'`): white in Photo mode,
    /// the warn fade in Video mode.
    public static func shutterFill(mode: CameraMode) -> MsgrAccentFill {
        mode == .video ? .fade(MsgrColor.cameraVideoShutterFill) : .flat(shutterFill)
    }

    /// The fill's side and corner radius (`innerSize: recording ? 30 : 66`, `innerRadius: recording ? 8 : 33`): the
    /// 66 pt circle, or the 30 pt square with 8 pt corners while a clip records.
    public static func shutterInner(recording: Bool) -> (size: CGFloat, cornerRadius: CGFloat) {
        recording
            ? (MsgrMetric.cameraRecordingShutterSize, MsgrMetric.cameraRecordingShutterRadius)
            : (shutterInnerSize, shutterInnerSize / 2)
    }

    /// The fill's shape change while a photo is taken (the artboard animates only Video's fill, so this is derived).
    public static let shutterCapturingScale = MsgrMetric.cameraShutterCapturingScale
    /// How long a Photo-mode press is held before it records (a shorter press is a photo).
    public static let holdToRecordDelay: Duration = .milliseconds(Int(MsgrMetric.cameraHoldToRecordDelay * 1000))

    /// The zoom scale a hold dragged `dragUp` points upwards asks for: 1 at rest, doubling every
    /// `cameraHoldZoomDistance`; dragging down never zooms out past where the hold began.
    public static func holdZoomScale(dragUp: CGFloat) -> Double {
        pow(2, Double(max(dragUp, 0) / MsgrMetric.cameraHoldZoomDistance))
    }

    public static let flipSize = MsgrMetric.cameraFlipSize
    public static let flipIconSize = MsgrMetric.cameraFlipIconSize
    /// Whether the shutter and Flip are live (MSGR-11.216-IOS): only with camera access; otherwise they are drawn
    /// disabled at `disabledOpacity` rather than as controls that silently do nothing.
    public static func capturesEnabled(permission: CameraPermission) -> Bool {
        permission == .authorized
    }

    /// A disabled capture control's opacity (MSGR-11.216-IOS; derived — the artboard draws no denied state).
    public static let disabledOpacity = MsgrMetric.cameraDisabledOpacity
    public static let hintTop = MsgrMetric.cameraHintTop
    public static let hint = MsgrColor.cameraHint

    // MARK: Viewfinder overlays

    public static let focusSize = MsgrMetric.cameraFocusSize
    public static let focusBorderWidth = MsgrMetric.cameraFocusBorderWidth
    public static let focusCornerRadius = MsgrMetric.cameraFocusCornerRadius
    public static let focusRing = MsgrColor.cameraFocusRing
    public static let gridLine = MsgrColor.cameraGridLine
    public static let gridLineWidth = MsgrMetric.cameraGridLineWidth

    /// A downward swipe at least this long (and more down than sideways) closes the camera.
    public static let dismissSwipeDistance = MsgrMetric.cameraDismissSwipeDistance

    /// Whether a drag's `translation` is the swipe down that closes the camera.
    public static func isDismissSwipe(_ translation: CGSize) -> Bool {
        translation.height >= dismissSwipeDistance && translation.height > abs(translation.width)
    }

    // MARK: Motion (the ticket's Reduce Motion rule)

    /// The shutter's shape animation (the artboard's `transition: all .2s cubic-bezier(.2,.9,.3,1.25)`), or none under
    /// Reduce Motion. The 1 pt press growth is turned off there too (`pressOverride`).
    public static func shutterAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.2, 0.9, 0.3, 1.25, duration: 0.2)
    }

    // MARK: Type

    /// The status line (Hanken 600, 12 pt): it scales with Dynamic Type.
    static var statusFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.cameraStatusTextSize)
    }

    /// The recording timer (JetBrains Mono 500, 13 pt), scaling with the status line.
    static var timerFont: Font {
        MsgrFont.scaled(MsgrFont.monoMedium, size: MsgrMetric.cameraTimerTextSize)
    }

    /// The hint (Hanken 400, 12 pt): it scales with Dynamic Type.
    static var hintFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.cameraHintTextSize)
    }

    /// The flash word, the pills and the mode switch keep their size inside their fixed chips, like the icons.
    static var flashFont: Font {
        .custom(MsgrFont.bodySemiBold, fixedSize: MsgrMetric.cameraFlashTextSize)
    }

    static var zoomFont: Font {
        .custom(MsgrFont.bodySemiBold, fixedSize: MsgrMetric.cameraZoomTextSize)
    }

    static var modeFont: Font {
        .custom(MsgrFont.bodySemiBold, fixedSize: MsgrMetric.cameraModeTextSize)
    }

    /// The denied message's title and body (the existing body sizes; the artboard draws no denied state).
    static var deniedTitleFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }

    static var deniedBodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.captionSize)
    }

    /// Which text scales with Dynamic Type (the ticket: the hint and the status line) — the rest keeps its size.
    public enum TextRole: CaseIterable, Sendable {
        case status, hint, flashWord, zoomPill, modePill

        public var scalesWithDynamicType: Bool {
            self == .status || self == .hint
        }
    }

    // MARK: Layout (MSGR-31.2-IOS tablet rule)

    /// Where the control area sits: under the viewfinder on a phone (and in portrait), on the right edge of a large
    /// centred sheet on a regular-width device in landscape. No tablet artboard exists, so the landscape layout keeps
    /// every phone value and only moves the control area.
    public enum Layout: Equatable, Sendable {
        /// The phone layout: full screen, control area along the bottom.
        case bottomControls
        /// The tablet landscape layout: a centred sheet `sheetSize` large, control area along its right edge.
        case trailingControls(sheetSize: CGSize)
    }

    /// The layout for a container `size` at a horizontal size class (`regularWidth`).
    public static func layout(regularWidth: Bool, size: CGSize) -> Layout {
        guard regularWidth, size.width > size.height else { return .bottomControls }
        let fraction = MsgrMetric.cameraTabletSheetFraction
        return .trailingControls(sheetSize: CGSize(width: size.width * fraction, height: size.height * fraction))
    }
}
