import Foundation

/// A tool of the review's edit toolbar (MSGR-31.16-IOS, design/msgr/CameraSend.dc.html: the dark chip top right).
/// Crop and rotate, then Draw (MSGR-31.17-IOS), in the design's `tools` order; Add text and Blur faces add their cases
/// to the same chip.
public enum CameraEditTool: String, CaseIterable, Sendable {
    case cropRotate
    case draw
}

/// MSGR-31.16-IOS: the review's edit tools over its ONE `CameraEditList`. Edits apply to photos only — a clip's review
/// shows no edit tool and refuses every edit. The list lives in this model (memory) only: Back discards the capture and
/// the model with it, and the list is flattened into the photo only inside Send (`flattenedRequest`).
public extension CameraSendModel {
    /// Whether the edit toolbar is shown: a photo capture only.
    var showsEditTools: Bool {
        capture?.kind == .photo
    }

    /// Whether `tool` is the active one (drawn white with dark ink, read as selected).
    func isActive(_ tool: CameraEditTool) -> Bool {
        activeTool == tool
    }

    /// A tap on a tool's button: makes it the active tool, or (when it already is) puts it away. Ignored for a clip.
    func toggleTool(_ tool: CameraEditTool) {
        guard showsEditTools else { return }
        activeTool = activeTool == tool ? nil : tool
        // MSGR-31.17-IOS: a stroke still under the finger is never committed by switching tools.
        pendingStroke = []
    }

    /// Crop and rotate's ratio pills and free crop: sets the crop. Ignored for a clip.
    func setCrop(_ crop: CameraCrop) {
        guard showsEditTools else { return }
        editList.setCrop(crop)
    }

    /// Crop and rotate's rotate button: turns the photo 90° clockwise. Ignored for a clip.
    func rotate() {
        guard showsEditTools else { return }
        editList.rotateClockwise()
    }

    /// `request` with the edit list flattened into its photo — off the main actor, inside the send. An unedited list
    /// returns `request` unchanged. The capture's file is never rewritten: only the request's bytes change, and the
    /// shell's pipeline then strips their metadata and seals them. Throws when the photo could not be flattened; the
    /// send then sends nothing, never the unedited original.
    nonisolated static func flattenedRequest(
        _ request: CameraSendRequest, edits: CameraEditList
    ) throws(CameraEditFlattenError) -> CameraSendRequest {
        guard !edits.isIdentity, request.capture.kind == .photo else { return request }
        let data = try CameraEditFlattener.flatten(request.capture.data, edits: edits)
        return CameraSendRequest(
            capture: CameraCapture(fileURL: request.capture.fileURL, data: data, kind: request.capture.kind),
            caption: request.caption,
            conversationIDs: request.conversationIDs,
            myStory: request.myStory,
            viewOnce: request.viewOnce,
            hd: request.hd
        )
    }
}
