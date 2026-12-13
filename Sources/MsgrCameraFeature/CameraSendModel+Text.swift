import CoreGraphics
import Foundation

/// MSGR-31.18-IOS: Add text over the review's ONE `CameraEditList`, for a photo and a clip alike. Done places the
/// draft as a text item at the picture's centre; a drag moves it and a pinch resizes it. The items live in the list
/// (memory) only: a photo's are flattened into it and a clip's burned into its frames inside Send (`preparedRequest`),
/// before the shell's pipeline strips the metadata and seals the result; Back discards them with the capture.
public extension CameraSendModel {
    /// Done (or Return) in Add text's field: places the draft at the centre at scale 1 and puts the tool away. A blank
    /// draft places nothing.
    func commitText() {
        guard isAvailable(.addText) else { return }
        editList.addText(textDraft)
        textDraft = ""
        if isActive(.addText) {
            activeTool = nil
        }
    }

    /// A drag ended on item `id`: its centre is now `center` (unit coordinates of the edited picture).
    func moveText(id: Int, to center: CGPoint) {
        guard isAvailable(.addText) else { return }
        editList.moveText(id: id, to: center)
    }

    /// A pinch ended on item `id`: its scale is now `scale`.
    func scaleText(id: Int, to scale: CGFloat) {
        guard isAvailable(.addText) else { return }
        editList.scaleText(id: id, to: scale)
    }

    /// Whether the swipe-down discard is off: while a drag on the capture means something else — a free crop, or
    /// moving a text item.
    var suspendsDismissSwipe: Bool {
        isActive(.cropRotate) || isActive(.addText) || !editList.texts.isEmpty
    }

    /// `request` ready for the seam, off the main actor, inside the send: a photo flattened (`flattenedRequest`); a
    /// clip with text burned into a NEW protected clip in `store` (`CameraVideoBurner.burn`), returned as `burned` —
    /// already marked in flight, which the caller ends and deletes once the send returned, whatever its outcome. A clip
    /// without text, and an unedited photo, are returned unchanged. Throws when the edits could not be applied; the
    /// send then sends nothing.
    nonisolated static func preparedRequest(
        _ request: CameraSendRequest, edits: CameraEditList, store: CameraCaptureStore
    ) async throws(CameraEditFlattenError) -> (request: CameraSendRequest, burned: CameraCapture?) {
        switch request.capture.kind {
        case .photo:
            return try (flattenedRequest(request, edits: edits), nil)
        case .video:
            guard !edits.texts.isEmpty else { return (request, nil) }
            let burned = try await CameraVideoBurner.burn(request.capture, texts: edits.texts, store: store)
            return (request.replacingCapture(burned), burned)
        }
    }
}
