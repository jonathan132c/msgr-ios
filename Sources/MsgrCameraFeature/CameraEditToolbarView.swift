import CoreGraphics
import MsgrDesign
import SwiftUI

/// The review's edit toolbar (MSGR-31.16-IOS, design/msgr/CameraSend.dc.html: `role="toolbar" aria-label="Edit"`, top
/// right): one 44 pt button per tool on its own dark chip, the active tool white with dark ink. Each button is a
/// toggle whose pressed state is its selected trait. It holds the capture's `availableTools`: Crop and rotate, Draw and
/// Add text for a photo, only Add text for a clip (MSGR-31.18-IOS).
struct CameraEditToolbar: View {
    @Bindable var model: CameraSendModel

    var body: some View {
        HStack(spacing: CameraSendStyle.editGap) {
            ForEach(model.availableTools, id: \.self) { tool in
                toolButton(tool)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(CameraSendPresenter.editToolbarLabel)
        .accessibilityIdentifier("camera-edit-toolbar")
    }

    private func toolButton(_ tool: CameraEditTool) -> some View {
        let active = model.isActive(tool)
        return Button { model.toggleTool(tool) } label: {
            Text(CameraSendPresenter.toolGlyph(tool))
                .font(CameraSendStyle.toolFont)
                .foregroundStyle(CameraSendStyle.toolInk(active: active))
                .frame(width: CameraSendStyle.editButtonSize, height: CameraSendStyle.editButtonSize)
                .background(
                    CameraSendStyle.toolFill(active: active),
                    in: RoundedRectangle(cornerRadius: CameraSendStyle.editCornerRadius)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(CameraSendPresenter.toolLabel(tool))
        .accessibilityAddTraits(active ? [.isToggle, .isSelected] : [.isToggle])
        .accessibilityIdentifier(tool.identifier)
    }
}

extension CameraEditTool {
    /// The tool button's accessibility identifier.
    var identifier: String {
        switch self {
        case .cropRotate: "camera-edit-crop-rotate"
        case .draw: "camera-edit-draw"
        case .addText: "camera-edit-add-text"
        case .blurFaces: "camera-edit-blur-faces"
        }
    }
}

/// Crop and rotate's panel under the top row while the tool is active: the preset ratio pills (the picked one white
/// with dark ink, selected) and the rotate button. A free crop is a drag across the photo (`CameraEditedPhoto`).
struct CameraEditPanel: View {
    @Bindable var model: CameraSendModel

    var body: some View {
        HStack(spacing: CameraSendStyle.editGap) {
            Spacer(minLength: 0)
            ForEach(CameraCrop.presets, id: \.self) { crop in
                pill(crop)
            }
            Button { model.rotate() } label: {
                CameraIcon(systemName: "rotate.right", size: CameraStyle.closeIconSize)
                    .foregroundStyle(CameraSendStyle.toolInk(active: false))
                    .frame(width: CameraSendStyle.editButtonSize, height: CameraSendStyle.editButtonSize)
                    .background(
                        CameraSendStyle.toolFill(active: false),
                        in: RoundedRectangle(cornerRadius: CameraSendStyle.editCornerRadius)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityLabel(CameraSendPresenter.rotateLabel)
            .accessibilityIdentifier("camera-edit-rotate")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-edit-panel")
    }

    private func pill(_ crop: CameraCrop) -> some View {
        let picked = model.editList.crop == crop
        let label = CameraSendPresenter.cropLabel(crop) ?? ""
        return Button { model.setCrop(crop) } label: {
            Text(label)
                .font(CameraSendStyle.editPillFont)
                .foregroundStyle(CameraSendStyle.toolInk(active: picked))
                .padding(.horizontal, CameraSendStyle.editPillPadding)
                .frame(minWidth: CameraSendStyle.editPillMinWidth)
                .frame(height: CameraSendStyle.editPillHeight)
                .background(
                    CameraSendStyle.toolFill(active: picked),
                    in: RoundedRectangle(cornerRadius: CameraSendStyle.editPillCornerRadius)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .fixedSize()
        .accessibilityLabel(label)
        .accessibilityAddTraits(picked ? [.isSelected] : [])
        .accessibilityIdentifier("camera-edit-ratio-\(Self.slug(crop))")
    }

    /// `original`, `square`, `4-3`, `16-9`.
    static func slug(_ crop: CameraCrop) -> String {
        (CameraSendPresenter.cropLabel(crop) ?? "free").lowercased().replacingOccurrences(of: ":", with: "-")
    }
}

/// The captured photo with its edits drawn non-destructively over the review's display decode, through the SAME
/// `CameraEditFlattener.render` Send flattens with: turned and cropped at rest; while Crop and rotate is active, the
/// whole turned photo with the crop frame over it (the rest veiled), where a drag sets a free crop. At rest, Add text's
/// items are drawn live over it (`CameraEditTextOverlay`, MSGR-31.18-IOS). The capture's bytes are never changed here.
struct CameraEditedPhoto: View {
    @Bindable var model: CameraSendModel
    let image: CGImage
    @State private var rendered: Rendered?

    var body: some View {
        let editing = model.isActive(.cropRotate)
        let drawing = model.isActive(.draw)
        let blurring = model.isActive(.blurFaces)
        let pixelSize = CGSize(width: image.width, height: image.height)
        let key = RenderKey(
            turns: model.editList.quarterTurns, crop: editing ? nil : model.editList.crop,
            strokes: model.editList.strokes, blurs: model.editList.blurs
        )
        // Until the new render lands, the previous one (or the decode) stays up, never a blank frame.
        // MSGR-11.236-IOS: deliberately NOT gated on `rendered?.key == key` — that would flash the unedited decode
        // on every rotate or ratio tap while the next render is in flight. Staleness is stopped where `rendered` is
        // assigned (`.task(id:)` below), so it is only ever the current key's render or the one it replaces.
        let shown = key.isIdentity ? image : rendered?.image ?? image
        GeometryReader { proxy in
            let picture = CGSize(width: shown.width, height: shown.height)
            let fitted = CameraEditList.fittedRect(content: picture, in: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                photo(shown)
                if editing {
                    cropFrame(fitted: fitted, picture: picture)
                } else {
                    // MSGR-31.18-IOS: the text items over the edited picture (hidden while the crop is reframed).
                    // MSGR-11.260-IOS: inert while Draw is active, so a stroke that starts on a text item reaches
                    // `drawDrag` below instead of moving the text (each item's high-priority drag would win it).
                    // MSGR-31.8-IOS: inert while Blur faces is active too, so a drag that starts on text adds a blur.
                    CameraEditTextOverlay(model: model, fitted: fitted)
                        .allowsHitTesting(!drawing && !blurring)
                }
                // MSGR-31.8-IOS: the blur areas' dashed outlines, only while Blur faces is active. The areas stay in
                // the edit list (and blurred in the render) when the tool is put away.
                if blurring {
                    CameraBlurOverlay(model: model, fitted: fitted, pixelSize: pixelSize)
                    CameraBlurStatus(state: model.faceDetection, fitted: fitted)
                }
                // MSGR-31.17-IOS: the stroke under the finger, and any committed stroke whose render is still in
                // flight, drawn live over the photo until the flattener's render shows it. MSGR-11.238-IOS: mounted
                // whether or not Draw is active, so a just-finished stroke does not blink away when Draw is turned
                // off, or switched to Crop and rotate, before its render lands. Once the render carries the stroke
                // `liveStrokes` is empty, so nothing is drawn twice; a render of another list (after an undo) yields
                // no live ink through the `starts(with:)` guard.
                CameraDrawStrokes(
                    model: model, fitted: fitted, pixelSize: pixelSize, rendered: rendered?.key.strokes ?? [],
                    drawing: drawing
                )
            }
            .contentShape(Rectangle())
            .gesture(freeCropDrag(fitted: fitted), including: editing ? .all : .subviews)
            .gesture(drawDrag(fitted: fitted, pixelSize: pixelSize), including: drawing ? .all : .subviews)
            .gesture(blurDrag(fitted: fitted, pixelSize: pixelSize), including: blurring ? .all : .subviews)
        }
        .task(id: key) {
            // A superseded (cancelled) render, or one for another key, is never applied, nor does it blank the frame.
            guard let next = await Self.render(image, key: key), !Task.isCancelled, next.key == key else { return }
            rendered = next
        }
    }

    private func photo(_ shown: CGImage) -> some View {
        Image(decorative: shown, scale: 1)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel(CameraSendPresenter.captureLabel(kind: .photo))
            .accessibilityAddTraits(.isImage)
            .accessibilityValue("\(shown.width)×\(shown.height)")
            .accessibilityIdentifier("camera-review-image")
    }

    private func cropFrame(fitted: CGRect, picture: CGSize) -> some View {
        let unit = model.editList.unitCropRect(for: picture)
        let crop = CGRect(
            x: fitted.minX + unit.minX * fitted.width, y: fitted.minY + unit.minY * fitted.height,
            width: unit.width * fitted.width, height: unit.height * fitted.height
        )
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(fitted)
                path.addRect(crop)
            }
            .fill(CameraSendStyle.cropVeil, style: FillStyle(eoFill: true))
            Path { $0.addRect(crop) }
                .stroke(CameraSendStyle.cropFrameStroke, lineWidth: CameraSendStyle.cropFrameWidth)
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(CameraSendPresenter.cropAreaLabel)
        .accessibilityValue(
            CameraSendPresenter.cropLabel(model.editList.crop) ?? CameraSendPresenter.freeCropValue
        )
        .accessibilityHint(CameraSendPresenter.cropAreaHint)
        .accessibilityIdentifier("camera-edit-crop-area")
    }

    private func freeCropDrag(fitted: CGRect) -> some Gesture {
        DragGesture(minimumDistance: CameraSendStyle.editGap).onChanged { drag in
            model.setCrop(CameraEditList.freeCrop(from: drag.startLocation, to: drag.location, in: fitted))
        }
    }

    /// MSGR-31.17-IOS: Draw's stroke, from the first touch (no minimum distance, so a tap leaves a dot) to the lift.
    private func drawDrag(fitted: CGRect, pixelSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                model.continueStroke(at: drag.location, fitted: fitted, pixelSize: pixelSize)
            }
            .onEnded { _ in
                model.endStroke(fitted: fitted, pixelSize: pixelSize)
            }
    }

    /// MSGR-31.8-IOS: Blur faces' area, from the start of a drag to its end; a tap on an area is the area's own.
    private func blurDrag(fitted: CGRect, pixelSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: CameraSendStyle.editGap).onEnded { drag in
            model.addBlurArea(from: drag.startLocation, to: drag.location, fitted: fitted, pixelSize: pixelSize)
        }
    }

    /// What is drawn: the turns, the crop unless the crop frame is being edited (nil), and the committed strokes
    /// (MSGR-31.17-IOS) and blur areas (MSGR-31.8-IOS).
    struct RenderKey: Hashable {
        let turns: Int
        let crop: CameraCrop?
        var strokes: [CameraStroke] = []
        var blurs: [CameraBlurArea] = []

        var isIdentity: Bool {
            turns == 0 && (crop == nil || crop == .original) && strokes.isEmpty && blurs.isEmpty
        }
    }

    struct Rendered: @unchecked Sendable {
        let key: RenderKey
        let image: CGImage
    }

    /// Renders `image` for `key` off the main actor; the display decode itself when nothing changes it, or when the
    /// flatten fails. `renderer` is the production `CameraEditFlattener.render` (the one Send flattens with); tests
    /// inject another to order a render against its cancellation.
    ///
    /// MSGR-11.236-IOS: cancelling the calling task (`.task(id:)` does when the key changes) reaches the detached
    /// render, so one that has not started is skipped, and a superseded render is never handed back (nil). A render
    /// that has already started still runs to its end, because the flattener is synchronous CoreGraphics; only its
    /// result is dropped.
    static func render(
        _ image: CGImage,
        key: RenderKey,
        renderer: @escaping @Sendable (CGImage, CameraEditList) throws -> CGImage = { image, edits in
            try CameraEditFlattener.render(image, edits: edits)
        }
    ) async -> Rendered? {
        let source = Rendered(key: key, image: image)
        let list = CameraEditList(
            quarterTurns: key.turns, crop: key.crop ?? .original, strokes: key.strokes, blurs: key.blurs
        )
        let work = Task.detached { () -> Rendered? in
            guard !Task.isCancelled else { return nil }
            guard !list.isIdentity, let drawn = try? renderer(source.image, list) else {
                return source
            }
            return Rendered(key: source.key, image: drawn)
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled else { return nil }
        return result
    }
}
