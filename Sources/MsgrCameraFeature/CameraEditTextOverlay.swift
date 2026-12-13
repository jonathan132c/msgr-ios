import CoreGraphics
import MsgrDesign
import SwiftUI

/// Add text's items drawn live over the review's picture (MSGR-31.18-IOS), each at `CameraTextLayout`'s share of the
/// picture drawn at `fitted` — the same placement Send flattens or burns — in the display font and the camera's white.
/// A drag moves an item and a pinch resizes it; both follow the finger live and land in the edit list when they end.
struct CameraEditTextOverlay: View {
    @Bindable var model: CameraSendModel
    /// Where the edited picture is drawn, in this view's coordinates.
    let fitted: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.editList.texts) { item in
                CameraEditTextItem(model: model, item: item, fitted: fitted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // MSGR-11.260-IOS: only an item's centre is kept inside the picture (`CameraTextItem.clamped`), so text near an
        // edge or scaled up overhangs it. Send's flatten and burn keep only the picture's own area, so the preview is
        // clipped to the same rectangle and shows exactly what is sent.
        .mask(alignment: .topLeading) {
            Rectangle()
                .frame(width: fitted.width, height: fitted.height)
                .offset(x: fitted.minX, y: fitted.minY)
        }
    }
}

/// One placed text item: its text (label), a hint, `camera-edit-text-item-<id>`. Its drag-and-pinch gestures have
/// VoiceOver equivalents (MSGR-11.260-IOS): four Move actions, and adjustable increment / decrement for its size.
struct CameraEditTextItem: View {
    @Bindable var model: CameraSendModel
    let item: CameraTextItem
    let fitted: CGRect
    @GestureState private var drag: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        let scale = CameraTextLayout.scaled(from: item.scale, magnification: pinch)
        let center = CameraTextLayout.movedCenter(from: item.center, translation: drag, in: fitted)
        Text(item.text)
            .font(CameraSendStyle.textFont(size: CameraTextLayout.fontSize(scale: scale, pictureSize: fitted.size)))
            .foregroundStyle(CameraSendStyle.textInk)
            .fixedSize()
            // MSGR-11.260-IOS: a small item still has a 44 pt touch target; the text stays centred in it.
            .frame(minWidth: CameraSendStyle.textItemMinTarget, minHeight: CameraSendStyle.textItemMinTarget)
            .contentShape(Rectangle())
            .highPriorityGesture(SimultaneousGesture(moving, resizing))
            .accessibilityElement()
            .accessibilityLabel(item.text)
            .accessibilityValue(CameraSendPresenter.textItemValue(scale: item.scale))
            .accessibilityHint(CameraSendPresenter.textItemHint)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resize(larger: true)
                case .decrement: resize(larger: false)
                @unknown default: break
                }
            }
            .accessibilityAction(named: CameraSendPresenter.textItemMoveLeft) { nudge(dx: -1, dy: 0) }
            .accessibilityAction(named: CameraSendPresenter.textItemMoveRight) { nudge(dx: 1, dy: 0) }
            .accessibilityAction(named: CameraSendPresenter.textItemMoveUp) { nudge(dx: 0, dy: -1) }
            .accessibilityAction(named: CameraSendPresenter.textItemMoveDown) { nudge(dx: 0, dy: 1) }
            .accessibilityIdentifier("camera-edit-text-item-\(item.id)")
            // Placed last, so the item's frame (and its accessibility frame) is its 44 pt target, not the picture's.
            .position(x: fitted.minX + center.x * fitted.width, y: fitted.minY + center.y * fitted.height)
    }

    /// The item as the edit list holds it now: two actions in a row, before the view has re-rendered, each build on the
    /// last one's result rather than on the value this view was drawn with.
    private var current: CameraTextItem {
        model.editList.texts.first { $0.id == item.id } ?? item
    }

    private func nudge(dx: CGFloat, dy: CGFloat) {
        model.moveText(id: item.id, to: CameraTextLayout.nudged(current.center, dx: dx, dy: dy))
    }

    private func resize(larger: Bool) {
        model.scaleText(id: item.id, to: CameraTextLayout.stepped(scale: current.scale, larger: larger))
    }

    private var moving: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
                model.moveText(
                    id: item.id,
                    to: CameraTextLayout.movedCenter(from: item.center, translation: value.translation, in: fitted)
                )
            }
    }

    private var resizing: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in
                model.scaleText(
                    id: item.id, to: CameraTextLayout.scaled(from: item.scale, magnification: value.magnification)
                )
            }
    }
}

/// Add text's panel under the top row while the tool is active: the entry field (styled like the message field, so its
/// height is the message field's `CameraSendStyle.fieldHeight`) and a
/// 44 pt Done that places the draft over the picture.
struct CameraEditTextPanel: View {
    @Bindable var model: CameraSendModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: CameraSendStyle.editGap) {
            TextField(
                CameraSendPresenter.textFieldLabel,
                text: $model.textDraft,
                prompt: Text(CameraSendPresenter.textFieldPlaceholder).foregroundStyle(CameraSendStyle.fieldInk)
            )
            .font(CameraSendStyle.fieldFont)
            .foregroundStyle(CameraSendStyle.fieldInk)
            .padding(.horizontal, CameraSendStyle.fieldPadding)
            .frame(minHeight: CameraSendStyle.fieldHeight)
            .background(
                CameraSendStyle.fieldFill,
                in: RoundedRectangle(cornerRadius: CameraSendStyle.fieldCornerRadius)
            )
            .focused($focused)
            .onSubmit { model.commitText() }
            .accessibilityIdentifier("camera-edit-text-field")
            Button { model.commitText() } label: {
                Text(CameraSendPresenter.textDoneLabel)
                    .font(CameraSendStyle.editPillFont)
                    .foregroundStyle(CameraSendStyle.toolInk(active: true))
                    .padding(.horizontal, CameraSendStyle.editPillPadding)
                    .frame(minWidth: CameraSendStyle.editPillMinWidth)
                    .frame(height: CameraSendStyle.editPillHeight)
                    .background(
                        CameraSendStyle.toolFill(active: true),
                        in: RoundedRectangle(cornerRadius: CameraSendStyle.editPillCornerRadius)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .fixedSize()
            .accessibilityLabel(CameraSendPresenter.textDoneLabel)
            .accessibilityIdentifier("camera-edit-text-done")
        }
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-edit-text-panel")
    }
}

/// The review's clip (`camera-review-video`, muted and looping) with its text items over it (MSGR-31.18-IOS).
struct CameraReviewVideo: View {
    @Bindable var model: CameraSendModel
    /// The clip's file.
    let url: URL

    var body: some View {
        ZStack {
            CameraVideoPreview(url: url)
                .accessibilityElement()
                .accessibilityLabel(CameraSendPresenter.captureLabel(kind: .video))
                .accessibilityValue(CameraReviewPlayback.review.accessibilityValue)
                .accessibilityIdentifier("camera-review-video")
            CameraVideoTextOverlay(model: model, url: url)
        }
    }
}

/// A clip's text items over its player (MSGR-31.18-IOS): the player draws the clip aspect-fit, so the items are placed
/// over the same fitted rectangle of the clip's shown size — the whole area until that size is known (or when the file
/// is not a movie AVFoundation reads).
struct CameraVideoTextOverlay: View {
    @Bindable var model: CameraSendModel
    let url: URL
    @State private var shownSize: CGSize?

    var body: some View {
        GeometryReader { proxy in
            let area = CGRect(origin: .zero, size: proxy.size)
            let fitted = shownSize.map { CameraEditList.fittedRect(content: $0, in: area) } ?? area
            CameraEditTextOverlay(model: model, fitted: fitted)
        }
        .task(id: url) {
            shownSize = await CameraVideoBurner.displaySize(of: url)
        }
    }
}
