import CoreGraphics

/// MSGR-31.17-IOS: Draw over the review's ONE `CameraEditList`. Each finished stroke is an entry of that list (memory
/// only), flattened into the photo only inside Send; Back discards the capture with it. Like every edit tool, Draw is
/// for photos only — a clip refuses every call here.
public extension CameraSendModel {
    /// Whether a swipe down on the capture may ask to discard: never while a tool is active (a drag on the photo is a
    /// free crop or a stroke then).
    var allowsDismissSwipe: Bool {
        activeTool == nil
    }

    /// Whether Undo stroke has a stroke to remove.
    var canUndoStroke: Bool {
        showsEditTools && !editList.strokes.isEmpty
    }

    /// One of the pen's three widths. Ignored for a clip.
    func setPenWidth(_ width: CameraPenWidth) {
        guard showsEditTools else { return }
        penWidth = width
    }

    /// One of the pen's colours. Ignored for a clip.
    func setPenColor(_ color: CameraPenColor) {
        guard showsEditTools else { return }
        penColor = color
    }

    /// The finger at `point` on the preview drawn in `fitted` (the turned, cropped picture of the `pixelSize` capture):
    /// extends the stroke being drawn. Only while Draw is active, and never for a clip.
    func continueStroke(at point: CGPoint, fitted: CGRect, pixelSize: CGSize) {
        guard showsEditTools, isActive(.draw) else { return }
        let unit = editList.unitPoint(fromView: point, fitted: fitted, pixelSize: pixelSize)
        if pendingStroke.last != unit {
            pendingStroke.append(unit)
        }
    }

    /// The finger lifted: the stroke being drawn becomes the edit list's last stroke, in the pen's colour and width
    /// (the on-screen width as a share of the picture's shorter side).
    func endStroke(fitted: CGRect, pixelSize: CGSize) {
        let points = pendingStroke
        pendingStroke = []
        guard showsEditTools, isActive(.draw), !points.isEmpty else { return }
        let width = editList.strokeWidthFraction(
            CameraSendStyle.penWidth(penWidth), fitted: fitted, pixelSize: pixelSize
        )
        editList.addStroke(CameraStroke(points: points, width: width, color: penColor))
    }

    /// Undo stroke: removes the last stroke only. Ignored for a clip.
    func undoStroke() {
        guard showsEditTools else { return }
        editList.undoLastStroke()
    }
}
