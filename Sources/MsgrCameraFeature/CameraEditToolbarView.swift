import CoreGraphics
import MsgrDesign
import SwiftUI

/// The review's edit toolbar (MSGR-31.16-IOS, design/msgr/CameraSend.dc.html: `role="toolbar" aria-label="Edit"`, top
/// right): one 44 pt button per tool on its own dark chip, the active tool white with dark ink. Each button is a
/// toggle whose pressed state is its selected trait. Shown for a photo only (the review leaves it out for a clip).
struct CameraEditToolbar: View {
    @Bindable var model: CameraSendModel

    var body: some View {
        HStack(spacing: CameraSendStyle.editGap) {
            ForEach(CameraEditTool.allCases, id: \.self) { tool in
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
/// whole turned photo with the crop frame over it (the rest veiled), where a drag sets a free crop. The capture's bytes
/// are never changed here.
struct CameraEditedPhoto: View {
    @Bindable var model: CameraSendModel
    let image: CGImage
    @State private var rendered: Rendered?

    var body: some View {
        let editing = model.isActive(.cropRotate)
        let key = RenderKey(turns: model.editList.quarterTurns, crop: editing ? nil : model.editList.crop)
        // Until the new render lands, the previous one (or the decode) stays up, never a blank frame.
        let shown = key.isIdentity ? image : rendered?.image ?? image
        GeometryReader { proxy in
            let picture = CGSize(width: shown.width, height: shown.height)
            let fitted = CameraEditList.fittedRect(content: picture, in: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                photo(shown)
                if editing {
                    cropFrame(fitted: fitted, picture: picture)
                }
            }
            .contentShape(Rectangle())
            .gesture(freeCropDrag(fitted: fitted), including: editing ? .all : .subviews)
        }
        .task(id: key) {
            rendered = await Self.render(image, key: key)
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

    /// What is drawn: the turns, and the crop unless the crop frame is being edited (nil).
    struct RenderKey: Hashable {
        let turns: Int
        let crop: CameraCrop?

        var isIdentity: Bool {
            turns == 0 && (crop == nil || crop == .original)
        }
    }

    private struct Rendered: @unchecked Sendable {
        let key: RenderKey
        let image: CGImage
    }

    /// Renders `image` for `key` off the main actor; the display decode itself when nothing changes it.
    private static func render(_ image: CGImage, key: RenderKey) async -> Rendered? {
        let source = Rendered(key: key, image: image)
        let list = CameraEditList(quarterTurns: key.turns, crop: key.crop ?? .original)
        return await Task.detached {
            guard !list.isIdentity, let drawn = try? CameraEditFlattener.render(source.image, edits: list) else {
                return source
            }
            return Rendered(key: source.key, image: drawn)
        }.value
    }
}
