import CoreGraphics

/// The camera's sizes (MSGR-31.2-IOS, design/msgr/Camera.dc.html — the Camera artboard's inline styles). Its colours
/// stay in Tokens+Camera.swift; these live beside Tokens.swift only for that file's length limit.
public extension MsgrMetric {
    // MARK: Layout

    /// The fixed control area under the viewfinder (`inset: 0 0 188px 0`, `height: 188px`).
    static let cameraControlAreaHeight: CGFloat = 188
    /// The viewfinder's bottom corners (`border-radius: 0 0 28px 28px`).
    static let cameraViewfinderCornerRadius: CGFloat = 28
    /// The top row's distance from the top of the screen (`top: 54px`).
    static let cameraTopOffset: CGFloat = 54
    /// The top row's inset from the screen's sides (`left: 12px; right: 12px`).
    static let cameraEdgeInset: CGFloat = 12
    /// Gap between the top row's buttons (`gap: 8px`).
    static let cameraTopGap: CGFloat = 8
    /// Side of Close and Grid (`width: 44px; height: 44px`), also Flash's height.
    static let cameraButtonSize: CGFloat = 44
    /// Corner radius of the top row's chips and the status chip (`border-radius: 15px`).
    static let cameraChipCornerRadius: CGFloat = 15
    /// The chip's background blur (`backdrop-filter: blur(12px)`).
    static let cameraChipBlur: CGFloat = 12

    // MARK: Top row

    /// Close's glyph (`width="22"`).
    static let cameraCloseIconSize: CGFloat = 22
    /// Flash's and Grid's glyphs (`width="20"`).
    static let cameraToolIconSize: CGFloat = 20
    /// Flash's leading / trailing padding (`padding: 0 14px 0 11px`).
    static let cameraFlashLeadingPadding: CGFloat = 11
    static let cameraFlashTrailingPadding: CGFloat = 14
    /// Gap between Flash's glyph and its word (`gap: 6px`).
    static let cameraFlashGap: CGFloat = 6
    /// The flash word's minimum width (`min-width: 26px`), so Auto / On / Off do not shift the row.
    static let cameraFlashWordMinWidth: CGFloat = 26
    /// The flash word (Hanken 600, `13px`).
    static let cameraFlashTextSize: CGFloat = 13

    // MARK: Status line

    /// The status chip's distance from the top of the screen (`top: 110px`), centred.
    static let cameraStatusTop: CGFloat = 110
    /// The status chip's height (`height: 30px`).
    static let cameraStatusHeight: CGFloat = 30
    /// Its horizontal padding (`padding: 0 12px`).
    static let cameraStatusPadding: CGFloat = 12
    /// Gap between the lock glyph and the text (`gap: 7px`).
    static let cameraStatusGap: CGFloat = 7
    /// The lock glyph (`width="13"`).
    static let cameraStatusIconSize: CGFloat = 13
    /// The status text (Hanken 600, `12px`).
    static let cameraStatusTextSize: CGFloat = 12

    // MARK: Zoom pills

    /// The zoom chip's distance above the bottom of the screen (`bottom: 206px`: 18 pt above the control area).
    static let cameraZoomBottom: CGFloat = 206
    /// Padding inside the zoom chip, and the gap between pills (`padding: 4px; gap: 4px`).
    static let cameraZoomPadding: CGFloat = 4
    /// The zoom chip's corner radius (`border-radius: 20px`).
    static let cameraZoomCornerRadius: CGFloat = 20
    /// A zoom pill (`min-width: 36px; height: 32px; padding: 0 8px; border-radius: 16px`).
    static let cameraZoomPillMinWidth: CGFloat = 36
    static let cameraPillHeight: CGFloat = 32
    static let cameraZoomPillPadding: CGFloat = 8
    static let cameraPillCornerRadius: CGFloat = 16
    /// A zoom pill's label (Hanken 600, `12px`).
    static let cameraZoomTextSize: CGFloat = 12

    // MARK: QR chip (MSGR-31.12-IOS)

    // The artboard does not draw the QR chip yet; the ticket names it "the camera's translucent dark chip (radius 15
    // pt, 44 pt tall, white 13 pt weight 600 text) centred above the zoom pills". Its fill and ink are the existing
    // `MsgrColor.cameraChip` / `MsgrColor.cameraInk`.

    /// The QR chip's height ("44 pt tall").
    static let cameraQRChipHeight: CGFloat = 44
    /// The QR chip's corner radius ("radius 15 pt", the top row's chip radius).
    static let cameraQRChipCornerRadius: CGFloat = 15
    /// The QR chip's text ("white 13 pt weight 600").
    static let cameraQRChipTextSize: CGFloat = 13
    /// The QR chip's side padding (derived: Flash's 14 pt trailing padding, the widest text chip drawn).
    static let cameraQRChipPadding: CGFloat = 14
    /// The space between the QR chip's bottom edge and the zoom chip's top edge (derived: the top row's 8 pt gap).
    static let cameraQRChipGap: CGFloat = 8

    // MARK: Control area

    /// The mode switch's distance from the top of the control area (`margin-top: 14px`).
    static let cameraModeTop: CGFloat = 14
    /// Gap between the Photo / Video pills (`gap: 6px`).
    static let cameraModeGap: CGFloat = 6
    /// A mode pill's horizontal padding (`padding: 0 14px`).
    static let cameraModePadding: CGFloat = 14
    /// A mode pill's label (Hanken 600, `13px`, `letter-spacing: .4px`, uppercase).
    static let cameraModeTextSize: CGFloat = 13
    static let cameraModeTracking: CGFloat = 0.4
    /// The capture row's distance below the mode switch (`margin-top: 16px`) and its side padding (`padding: 0 28px`).
    static let cameraCaptureRowTop: CGFloat = 16
    static let cameraCaptureRowInset: CGFloat = 28
    /// The photo picker (`width: 52px; height: 52px; border: 2px; border-radius: 16px`).
    static let cameraPickerSize: CGFloat = 52
    static let cameraPickerBorderWidth: CGFloat = 2
    static let cameraPickerCornerRadius: CGFloat = 16
    /// The shutter's ring (`width: 84px; height: 84px; border: 4px solid #fff`) and its Photo-mode fill (`66px`).
    static let cameraShutterSize: CGFloat = 84
    static let cameraShutterRingWidth: CGFloat = 4
    static let cameraShutterInnerSize: CGFloat = 66
    /// The Photo fill's scale while a photo is taken (derived: the artboard animates only Video's fill, 66 → 30 pt, on
    /// `transition: all .2s`), turned off with the rest of the shape animation under Reduce Motion.
    static let cameraShutterCapturingScale: CGFloat = 0.92
    /// Flip camera (`width: 52px; height: 52px; border-radius: 26px`) and its glyph (`width="24"`).
    static let cameraFlipSize: CGFloat = 52
    static let cameraFlipIconSize: CGFloat = 24
    /// The shutter's and Flip's opacity while camera access is denied (MSGR-11.216-IOS; derived — the artboard draws
    /// no denied state, so the controls dim to well under half their ink).
    static let cameraDisabledOpacity: CGFloat = 0.38
    /// The hint's distance below the capture row (`margin: 14px 0 0 0`) and its size (`font-size: 12px`).
    static let cameraHintTop: CGFloat = 14
    static let cameraHintTextSize: CGFloat = 12

    // MARK: Recording (MSGR-31.4-IOS, the Camera artboard's recording state)

    /// The shutter's fill while recording shrinks to a square (`innerSize: 30`, `innerRadius: 8`).
    static let cameraRecordingShutterSize: CGFloat = 30
    static let cameraRecordingShutterRadius: CGFloat = 8
    /// The status line's red dot (`width: 8px; height: 8px; border-radius: 4px`).
    static let cameraRecordingDotSize: CGFloat = 8
    /// The dot's pulse (`@keyframes rec{0%,100%{opacity:1}50%{opacity:.35}}`, `1.2s ease-in-out infinite`).
    static let cameraRecordingPulsePeriod: Double = 1.2
    static let cameraRecordingPulseMinOpacity: Double = 0.35
    /// The elapsed / limit timer (JetBrains Mono, `font-size: 13px`).
    static let cameraTimerTextSize: CGFloat = 13
    /// How long the shutter is held in Photo mode before it records (derived — the artboard has no gesture values; a
    /// shorter press is a photo).
    static let cameraHoldToRecordDelay: Double = 0.3
    /// How far a hold drags up to double the zoom (derived: "dragging up while holding zooms in").
    static let cameraHoldZoomDistance: CGFloat = 160

    // MARK: Viewfinder overlays

    /// The focus square (`width: 78px; height: 78px; border: 1.5px; border-radius: 18px`).
    static let cameraFocusSize: CGFloat = 78
    static let cameraFocusBorderWidth: CGFloat = 1.5
    static let cameraFocusCornerRadius: CGFloat = 18
    /// A grid line's width (`1px`).
    static let cameraGridLineWidth: CGFloat = 1

    /// How far a downward swipe travels before it closes the camera (the ticket's "swipe down dismisses it"; derived —
    /// the artboard has no gesture values).
    static let cameraDismissSwipeDistance: CGFloat = 120

    // MARK: Review and send (MSGR-31.14-IOS, design/msgr/CameraSend.dc.html)

    /// The Send to sheet (`height: 330px; border-radius: 26px 26px 0 0`); the capture fills the screen above it
    /// (`inset: 0 0 330px 0; border-radius: 0 0 24px 24px`).
    static let cameraSendSheetHeight: CGFloat = 330
    static let cameraSendSheetCornerRadius: CGFloat = 26
    static let cameraSendCaptureCornerRadius: CGFloat = 24
    /// The sheet's padding (`padding: 14px 16px 30px 16px`).
    static let cameraSendSheetTopPadding: CGFloat = 14
    static let cameraSendSheetSidePadding: CGFloat = 16
    static let cameraSendSheetBottomPadding: CGFloat = 30
    /// The sheet title "Send to" (Bricolage, `font-size: 20px`) and the note beside it (`font-size: 12px`).
    static let cameraSendTitleTextSize: CGFloat = 20
    static let cameraSendNoteTextSize: CGFloat = 12
    /// The search field (`margin-top: 10px; border-radius: 13px; gap: 8px; padding: 0 12px; font-size: 14px`, a 16 pt
    /// glyph). Its height is the shared 44 pt `searchFieldHeight`, not the artboard's 40 px, so the touch area meets
    /// the 44 pt minimum (MSGR-11.223-IOS).
    static let cameraSendSearchTop: CGFloat = 10
    static let cameraSendSearchCornerRadius: CGFloat = 13
    static let cameraSendSearchGap: CGFloat = 8
    static let cameraSendSearchPadding: CGFloat = 12
    static let cameraSendSearchTextSize: CGFloat = 14
    static let cameraSendSearchIconSize: CGFloat = 16
    /// The recipient list (`margin-top: 6px`) and a row (`height: 52px; gap: 12px; padding: 0 4px`).
    static let cameraSendListTop: CGFloat = 6
    static let cameraSendRowHeight: CGFloat = 52
    static let cameraSendRowGap: CGFloat = 12
    static let cameraSendRowPadding: CGFloat = 4
    /// A row's avatar tile (`width: 38px; height: 38px; border-radius: 13px; font-size: 13px`).
    static let cameraSendAvatarSize: CGFloat = 38
    static let cameraSendAvatarCornerRadius: CGFloat = 13
    static let cameraSendAvatarTextSize: CGFloat = 13
    /// A row's name (`font-weight: 600; font-size: 15px`) and subtitle (`font-size: 12px`).
    static let cameraSendRowNameTextSize: CGFloat = 15
    static let cameraSendRowSubtitleTextSize: CGFloat = 12
    /// The checkbox (`width: 22px; height: 22px; border-radius: 11px; border: 2px`) and its check (`width="12"`).
    static let cameraSendCheckboxSize: CGFloat = 22
    static let cameraSendCheckboxBorderWidth: CGFloat = 2
    static let cameraSendCheckSize: CGFloat = 12
    /// The Send button (`height: 50px; border-radius: 17px; font-size: 16px; gap: 8px`, an 18 pt arrow).
    static let cameraSendButtonHeight: CGFloat = 50
    static let cameraSendButtonCornerRadius: CGFloat = 17
    static let cameraSendButtonTextSize: CGFloat = 16
    static let cameraSendButtonGap: CGFloat = 8
    static let cameraSendButtonIconSize: CGFloat = 18
    /// The options row above the sheet (`bottom: 342px`: 12 pt above it) and its message field (`height: 44px;
    /// border-radius: 22px; padding: 0 16px; font-size: 15px`).
    static let cameraSendOptionsGap: CGFloat = 12
    static let cameraSendFieldHeight: CGFloat = 44
    static let cameraSendFieldCornerRadius: CGFloat = 22
    static let cameraSendFieldPadding: CGFloat = 16
    static let cameraSendFieldTextSize: CGFloat = 15
    /// The sheet never takes more than this share of the screen, so the capture stays in view at the largest Dynamic
    /// Type sizes (derived — the artboard draws one size).
    static let cameraSendSheetMaxFraction: CGFloat = 0.7

    // MARK: View once (MSGR-31.15-IOS, design/msgr/CameraSend.dc.html)

    /// The View once option beside the message field (`width: 44px; height: 44px; border-radius: 22px; font: 700 14px
    /// 'JetBrains Mono'`); the options row's gap (`gap: 8px`).
    static let cameraSendOnceSize: CGFloat = 44
    static let cameraSendOnceCornerRadius: CGFloat = 22
    static let cameraSendOnceTextSize: CGFloat = 14
    static let cameraSendOptionsRowGap: CGFloat = 8
    /// My story's row while View once is on (`opacity: dis ? '0.45' : '1'`).
    static let cameraSendDisabledRowOpacity: CGFloat = 0.45

    // MARK: HD (MSGR-31.6-IOS, design/msgr/CameraSend.dc.html)

    /// The HD option after View once (`height: 44px; padding: 0 12px; border-radius: 22px; font: 700 12px 'Hanken
    /// Grotesk'`).
    static let cameraSendHDHeight: CGFloat = 44
    static let cameraSendHDPadding: CGFloat = 12
    static let cameraSendHDCornerRadius: CGFloat = 22
    static let cameraSendHDTextSize: CGFloat = 12

    // MARK: Edit toolbar (MSGR-31.16-IOS, design/msgr/CameraSend.dc.html)

    /// The edit toolbar top right (`role="toolbar" aria-label="Edit"; display: flex; gap: 6px`) and each tool button
    /// on its dark chip (`width: 44px; height: 44px; border-radius: 15px; font: 700 15px 'Bricolage Grotesque'`).
    static let cameraSendEditButtonSize: CGFloat = 44
    static let cameraSendEditCornerRadius: CGFloat = 15
    static let cameraSendEditGap: CGFloat = 6
    static let cameraSendEditGlyphTextSize: CGFloat = 15
    /// The active tool's panel below the top row: its gap under the row, and its ratio pills — the options row's 44 pt
    /// capsule (`height: 44px; padding: 0 12px; border-radius: 22px; 12px` text, the HD option's values). Derived: the
    /// artboard draws the toolbar but not the Crop and rotate panel (MSGR-31.16-IOS).
    static let cameraSendEditPanelTop: CGFloat = 8
    static let cameraSendEditPillHeight: CGFloat = 44
    static let cameraSendEditPillPadding: CGFloat = 12
    static let cameraSendEditPillCornerRadius: CGFloat = 22
    static let cameraSendEditPillTextSize: CGFloat = 12
    /// The crop frame drawn over the capture while Crop and rotate is active (the artboard's 1.5 px tool outline,
    /// `outline: 1.5px`; derived, MSGR-31.16-IOS).
    static let cameraSendEditCropStrokeWidth: CGFloat = 1.5

    // MARK: Draw (MSGR-31.17-IOS)

    /// The Draw pen's three on-screen widths. No artboard value — CameraSend.dc.html draws the Draw tool but no Draw
    /// panel; derived so the thick line stays well inside the 44 pt Crop and rotate pills' scale.
    static let cameraSendDrawPenWidthThin: CGFloat = 4
    static let cameraSendDrawPenWidthMedium: CGFloat = 8
    static let cameraSendDrawPenWidthThick: CGFloat = 14
    /// A colour swatch's hit target, its dot and the ring around the picked one. No artboard value — CameraSend.dc.html
    /// draws the Draw tool but no Draw panel; derived from the Crop and rotate panel's 44 pt pills.
    static let cameraSendDrawSwatchSize: CGFloat = 44
    static let cameraSendDrawSwatchDot: CGFloat = 26
    static let cameraSendDrawSwatchRing: CGFloat = 36
    static let cameraSendDrawSwatchRingWidth: CGFloat = 2
    /// The gap between the Draw panel's two rows (widths + Undo stroke, then the colours): the edit toolbar's 6 pt gap.
    /// No artboard value — derived from the Crop and rotate panel.
    static let cameraSendDrawPanelRowGap: CGFloat = 6

    // MARK: Add text (MSGR-31.18-IOS, design/msgr/CameraSend.dc.html)

    // The CameraSend artboard draws the Add text tool button ('Add text', 'Aa') but no text item, so the item borrows
    // the story composer's canvas text (design/msgr/StoryCompose.dc.html: `font-family: 'Bricolage Grotesque';
    // font-weight: 700; font-size: 32px`, white) over the artboard's `$preview` width of 390. Its ink is the existing
    // white `MsgrColor.cameraInk`.

    /// A text item's size at scale 1 (`font-size: 32px`) on a picture whose short side is the reference width.
    static let cameraSendEditTextSize: CGFloat = 32
    /// The width the 32 pt size is drawn against (`"$preview":{"width":390}`): the size follows the picture's short
    /// side, so the flattened photo and the preview agree at any resolution.
    static let cameraSendEditTextReferenceWidth: CGFloat = 390
    /// How far a pinch shrinks or grows an item (derived — the artboard has no gesture values).
    static let cameraSendEditTextMinScale: CGFloat = 0.5
    static let cameraSendEditTextMaxScale: CGFloat = 4
    /// MSGR-11.260-IOS: how far one VoiceOver Move action shifts a text item, as a share of the picture's width or
    /// height (derived — the artboard has no accessibility values).
    static let cameraSendEditTextNudge: CGFloat = 0.05
    /// MSGR-11.260-IOS: the factor one VoiceOver adjust (swipe up / down) grows or shrinks a text item's scale by
    /// (derived), so 0.5 → 4 takes about nine steps.
    static let cameraSendEditTextScaleStep: CGFloat = 1.25

    // MARK: Blur faces (MSGR-31.8-IOS, design/msgr/CameraSend.dc.html)

    // The artboard draws a blur area as a circle with `outline: 1.5px dashed rgba(255,255,255,.7); outline-offset: 4px`
    // (its fill, `backdrop-filter: blur(14px)`, is the blur itself — the flattener's pass here). The dash and gap
    // lengths are not in the artboard: derived (MSGR-31.8-IOS) from the 1.5 pt line, the way a browser draws `dashed`.

    /// The dashed outline's line width (`outline: 1.5px`).
    static let cameraSendBlurOutlineWidth: CGFloat = 1.5
    /// How far the outline sits outside the area (`outline-offset: 4px`).
    static let cameraSendBlurOutlineOffset: CGFloat = 4
    /// Dash and gap lengths of the outline (derived, MSGR-31.8-IOS: 4 and 2.67 line widths; no artboard value).
    static let cameraSendBlurDash: CGFloat = 6
    static let cameraSendBlurDashGap: CGFloat = 4

    // MARK: Tablet (MSGR-31.2-IOS: no tablet camera artboard exists)

    /// The landscape sheet's share of the screen on a regular-width device: large and centred. No artboard draws the
    /// tablet camera, so this is the ticket's "large centred sheet" at nine tenths of each side.
    static let cameraTabletSheetFraction: CGFloat = 0.9
}
