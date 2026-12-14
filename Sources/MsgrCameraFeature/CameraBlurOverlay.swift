import CoreGraphics
import SwiftUI

/// Blur faces' areas drawn over the review's picture while the tool is active (MSGR-31.8-IOS, design/msgr/
/// CameraSend.dc.html: `outline: 1.5px dashed rgba(255,255,255,.7); outline-offset: 4px`): one dashed rectangle per
/// area, outset by the artboard's 4 pt, around the area's rectangle in `fitted`, the picture as the preview draws it.
/// The blur itself is the preview's render (the flattener's pass over the area's whole rectangle, so the outline
/// encloses exactly what is blurred), not drawn here.
///
/// Each area is a button: a tap, or VoiceOver's default action, removes it (`camera-edit-blur-item-<index>`, at least
/// 44 pt on each axis). The layer (`camera-edit-blur-area`) reads how many areas there are and offers "Add blur area",
/// because a drag cannot be made without sight; a drag across the photo adds one (`CameraEditedPhoto`).
struct CameraBlurOverlay: View {
    @Bindable var model: CameraSendModel
    /// Where the edited picture is drawn, in this view's coordinates.
    let fitted: CGRect
    /// The capture's pixel size (before any turn), which the edit list maps the picture through.
    let pixelSize: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.editList.blurs.enumerated()), id: \.offset) { index, area in
                item(index, area)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // An area a crop cuts is shown only where the picture is, like the text items.
        .mask(alignment: .topLeading) {
            Rectangle()
                .frame(width: fitted.width, height: fitted.height)
                .offset(x: fitted.minX, y: fitted.minY)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(CameraSendPresenter.blurLayerLabel)
        .accessibilityValue(CameraSendPresenter.blurCountValue(model.editList.blurs.count))
        .accessibilityHint(CameraSendPresenter.blurLayerHint)
        .accessibilityAction(named: CameraSendPresenter.addBlurAreaLabel) {
            model.addCentredBlurArea(pixelSize: pixelSize)
        }
        .accessibilityIdentifier("camera-edit-blur-area")
    }

    private func item(_ index: Int, _ area: CameraBlurArea) -> some View {
        let offset = CameraSendStyle.blurOutlineOffset
        let outline = model.editList.viewRect(of: area, fitted: fitted, pixelSize: pixelSize)
            .insetBy(dx: -offset, dy: -offset)
        let target = CameraSendStyle.blurItemMinTarget
        return Rectangle()
            .stroke(
                CameraSendStyle.blurOutline,
                style: StrokeStyle(lineWidth: CameraSendStyle.blurOutlineWidth, dash: CameraSendStyle.blurOutlineDash)
            )
            .frame(width: outline.width, height: outline.height)
            .frame(minWidth: target, minHeight: target)
            .contentShape(Rectangle())
            .onTapGesture { model.removeBlurArea(index: index) }
            .accessibilityElement()
            .accessibilityLabel(CameraSendPresenter.blurItemLabel(area.origin))
            .accessibilityHint(CameraSendPresenter.blurItemHint)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.removeBlurArea(index: index) }
            .accessibilityIdentifier("camera-edit-blur-item-\(index)")
            // Placed last, so the item's frame (and its accessibility frame) is its own, not the picture's.
            .position(x: outline.midX, y: outline.midY)
    }
}

/// Where Blur faces' detection stands, at the top of the picture while the tool is active (`camera-edit-blur-status`,
/// `CameraSendPresenter.faceDetectionStatus`): "Finding faces…" while it runs (Send is disabled meanwhile), and a
/// photo with no face or a failed detection each say so — otherwise all three would look the same, no outline at all.
/// Nothing is drawn once faces were found. It never takes a touch, so a drag across it still adds an area.
struct CameraBlurStatus: View {
    let state: CameraFaceDetectionState
    /// Where the edited picture is drawn, in this view's coordinates.
    let fitted: CGRect

    var body: some View {
        if let status = CameraSendPresenter.faceDetectionStatus(state) {
            Text(status)
                .font(CameraSendStyle.editPillFont)
                .foregroundStyle(CameraSendStyle.blurStatusInk)
                .padding(.horizontal, CameraSendStyle.editPillPadding)
                .frame(minHeight: CameraSendStyle.editPillHeight)
                .background(CameraSendStyle.blurStatusFill, in: Capsule())
                .frame(width: fitted.width)
                .padding(.top, CameraSendStyle.editPanelTop)
                .offset(x: fitted.minX, y: fitted.minY)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityIdentifier("camera-edit-blur-status")
        }
    }
}
