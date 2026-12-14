import Foundation

/// A tool of the review's edit toolbar (MSGR-31.16-IOS, design/msgr/CameraSend.dc.html: the dark chip top right).
/// Crop and rotate, then Draw (MSGR-31.17-IOS), then Add text (MSGR-31.18-IOS), then Blur faces (MSGR-31.8-IOS), in
/// the design's `tools` order: the four 44 pt buttons of the chip.
public enum CameraEditTool: String, CaseIterable, Sendable {
    case cropRotate
    case draw
    case addText
    case blurFaces
}

/// MSGR-31.16-IOS: the review's edit tools over its ONE `CameraEditList`. Crop and rotate, Draw and Blur faces apply to
/// photos only; MSGR-31.18-IOS's Add text applies to photos and clips, so a clip's toolbar shows only Add text and
/// refuses every other edit. The list lives in this model (memory) only: Back discards the capture and the model with
/// it, and the list is flattened into the photo (`flattenedRequest`) or burned into the clip (`preparedRequest`) only
/// inside
/// Send.
public extension CameraSendModel {
    /// The tools this capture's toolbar offers, in order: every tool for a photo, only Add text for a clip, none
    /// without a capture.
    var availableTools: [CameraEditTool] {
        switch capture?.kind {
        case .photo: CameraEditTool.allCases
        case .video: [.addText]
        case nil: []
        }
    }

    /// Whether this capture offers `tool`.
    func isAvailable(_ tool: CameraEditTool) -> Bool {
        availableTools.contains(tool)
    }

    /// Whether the edit toolbar is shown: whenever the capture offers a tool (a clip offers Add text).
    var showsEditTools: Bool {
        !availableTools.isEmpty
    }

    /// Whether `tool` is the active one (drawn white with dark ink, read as selected).
    func isActive(_ tool: CameraEditTool) -> Bool {
        activeTool == tool
    }

    /// A tap on a tool's button: makes it the active tool, or (when it already is) puts it away. A tool the capture
    /// does not offer is ignored. Turning Add text on starts an empty draft; turning Blur faces on starts the one
    /// on-device face detection of this capture (MSGR-31.8-IOS).
    func toggleTool(_ tool: CameraEditTool) {
        guard isAvailable(tool) else { return }
        let turningOn = activeTool != tool
        activeTool = turningOn ? tool : nil
        // MSGR-31.17-IOS: a stroke still under the finger is never committed by switching tools.
        pendingStroke = []
        if turningOn, tool == .addText {
            textDraft = ""
        }
        if turningOn, tool == .blurFaces {
            startFaceDetection()
        }
    }

    /// Crop and rotate's ratio pills and free crop: sets the crop. Ignored for a clip.
    func setCrop(_ crop: CameraCrop) {
        guard isAvailable(.cropRotate) else { return }
        editList.setCrop(crop)
    }

    /// Crop and rotate's rotate button: turns the photo 90° clockwise. Ignored for a clip.
    func rotate() {
        guard isAvailable(.cropRotate) else { return }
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
        return request.replacingCapture(
            CameraCapture(fileURL: request.capture.fileURL, data: data, kind: request.capture.kind)
        )
    }
}

extension CameraSendRequest {
    /// The same request carrying `capture` instead (the flattened photo, or the burned clip).
    func replacingCapture(_ capture: CameraCapture) -> CameraSendRequest {
        CameraSendRequest(
            capture: capture,
            caption: caption,
            conversationIDs: conversationIDs,
            myStory: myStory,
            viewOnce: viewOnce,
            hd: hd
        )
    }
}
