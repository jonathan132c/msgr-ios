import CoreGraphics
import MsgrDesign
import SwiftUI

/// Draw's panel under the top row while the tool is active (MSGR-31.17-IOS). CameraSend.dc.html draws the Draw tool
/// but no Draw panel, so it follows Crop and rotate's: trailing-aligned 44 pt controls on the dark chip, the picked one
/// white with dark ink and read as selected. Nine 44 pt controls do not fit one row, so it has two — the three pen
/// widths and Undo stroke, then the five colours.
struct CameraDrawPanel: View {
    @Bindable var model: CameraSendModel

    var body: some View {
        VStack(alignment: .trailing, spacing: CameraSendStyle.drawPanelRowGap) {
            HStack(spacing: CameraSendStyle.editGap) {
                Spacer(minLength: 0)
                ForEach(CameraPenWidth.allCases, id: \.self) { width in
                    widthButton(width)
                }
                undoButton
            }
            HStack(spacing: CameraSendStyle.editGap) {
                Spacer(minLength: 0)
                ForEach(CameraPenColor.allCases, id: \.self) { color in
                    swatch(color)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-edit-draw-panel")
    }

    private func widthButton(_ width: CameraPenWidth) -> some View {
        let picked = model.penWidth == width
        return Button { model.setPenWidth(width) } label: {
            Circle()
                .fill(CameraSendStyle.toolInk(active: picked))
                .frame(width: CameraSendStyle.penWidth(width), height: CameraSendStyle.penWidth(width))
                .frame(width: CameraSendStyle.editButtonSize, height: CameraSendStyle.editButtonSize)
                .background(
                    CameraSendStyle.toolFill(active: picked),
                    in: RoundedRectangle(cornerRadius: CameraSendStyle.editCornerRadius)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(CameraSendPresenter.penWidthLabel(width))
        .accessibilityAddTraits(picked ? [.isSelected] : [])
        .accessibilityIdentifier("camera-edit-pen-width-\(width.rawValue)")
    }

    private var undoButton: some View {
        let enabled = model.canUndoStroke
        return Button { model.undoStroke() } label: {
            CameraIcon(systemName: "arrow.uturn.backward", size: CameraStyle.closeIconSize)
                .foregroundStyle(CameraSendStyle.toolInk(active: false))
                .frame(width: CameraSendStyle.editButtonSize, height: CameraSendStyle.editButtonSize)
                .background(
                    CameraSendStyle.toolFill(active: false),
                    in: RoundedRectangle(cornerRadius: CameraSendStyle.editCornerRadius)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .opacity(CameraSendStyle.undoOpacity(enabled: enabled))
        .disabled(!enabled)
        .accessibilityLabel(CameraSendPresenter.undoStrokeLabel)
        .accessibilityIdentifier("camera-edit-undo-stroke")
    }

    private func swatch(_ color: CameraPenColor) -> some View {
        let picked = model.penColor == color
        return Button { model.setPenColor(color) } label: {
            ZStack {
                if picked {
                    Circle()
                        .strokeBorder(CameraSendStyle.swatchRingInk, lineWidth: CameraSendStyle.swatchRingWidth)
                        .frame(width: CameraSendStyle.swatchRing, height: CameraSendStyle.swatchRing)
                }
                Circle()
                    .fill(CameraSendStyle.penColor(color))
                    .frame(width: CameraSendStyle.swatchDot, height: CameraSendStyle.swatchDot)
            }
            .frame(width: CameraSendStyle.swatchSize, height: CameraSendStyle.swatchSize)
            .background(
                CameraSendStyle.toolFill(active: false),
                in: RoundedRectangle(cornerRadius: CameraSendStyle.editCornerRadius)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(CameraSendPresenter.penColorLabel(color))
        .accessibilityAddTraits(picked ? [.isSelected] : [])
        .accessibilityIdentifier("camera-edit-pen-color-\(Self.slug(color))")
    }

    /// `white`, `ink-blue`, `ink-purple`, `warn-1`, `tint-green`: the palette's own names.
    static func slug(_ color: CameraPenColor) -> String {
        switch color {
        case .white: "white"
        case .inkBlue: "ink-blue"
        case .inkPurple: "ink-purple"
        case .warn1: "warn-1"
        case .tintGreen: "tint-green"
        }
    }
}

/// The live ink over the photo (MSGR-31.17-IOS): the stroke under the finger, and the committed strokes the flattener's
/// preview render (`rendered`, the strokes the shown picture already carries) has not drawn yet, so no stroke blinks
/// away. While Draw is active (`drawing`) it also holds the drawing area (`camera-edit-draw-area`, read with its stroke
/// count); while Draw is off it draws only those not-yet-rendered committed strokes (MSGR-11.238-IOS), so a stroke
/// just finished stays up when Draw is turned off, or switched to Crop and rotate, before its render lands.
struct CameraDrawStrokes: View {
    @Bindable var model: CameraSendModel
    let fitted: CGRect
    let pixelSize: CGSize
    let rendered: [CameraStroke]
    let drawing: Bool

    var body: some View {
        let list = model.editList
        ZStack(alignment: .topLeading) {
            ForEach(Array(liveStrokes(list).enumerated()), id: \.offset) { _, stroke in
                ink(stroke, list: list)
            }
            if drawing {
                Color.clear
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: fitted.midX, y: fitted.midY)
                    .accessibilityElement()
                    .accessibilityLabel(CameraSendPresenter.drawAreaLabel)
                    .accessibilityValue(CameraSendPresenter.strokeCountValue(list.strokes.count))
                    .accessibilityHint(CameraSendPresenter.drawAreaHint)
                    .accessibilityIdentifier("camera-edit-draw-area")
            }
        }
        .allowsHitTesting(false)
    }

    /// The committed strokes past the rendered ones (none when the render is of another list, e.g. after an undo),
    /// then — only while Draw is active — the stroke being drawn.
    private func liveStrokes(_ list: CameraEditList) -> [CameraStroke] {
        let committed = list.strokes.starts(with: rendered) ? Array(list.strokes.dropFirst(rendered.count)) : []
        guard drawing, !model.pendingStroke.isEmpty else { return committed }
        let width = list.strokeWidthFraction(
            CameraSendStyle.penWidth(model.penWidth), fitted: fitted, pixelSize: pixelSize
        )
        return committed + [CameraStroke(points: model.pendingStroke, width: width, color: model.penColor)]
    }

    @ViewBuilder
    private func ink(_ stroke: CameraStroke, list: CameraEditList) -> some View {
        let points = stroke.points.map { list.viewPoint(fromUnit: $0, fitted: fitted, pixelSize: pixelSize) }
        let lineWidth = list.viewLineWidth(stroke.width, fitted: fitted, pixelSize: pixelSize)
        let color = CameraSendStyle.penColor(stroke.color)
        if points.count == 1, let point = points.first {
            Path(ellipseIn: CGRect(
                x: point.x - lineWidth / 2, y: point.y - lineWidth / 2, width: lineWidth, height: lineWidth
            ))
            .fill(color)
            .accessibilityHidden(true)
        } else {
            Path { $0.addLines(points) }
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                .accessibilityHidden(true)
        }
    }
}
