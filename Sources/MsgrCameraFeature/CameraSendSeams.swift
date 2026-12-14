import CoreGraphics
import Foundation

/// One chat the review can send a capture to (MSGR-31.14-IOS): the conversation picker's data (MSGR-28.4-IOS — an
/// accepted, unblocked chat) as plain values. `id` is an opaque conversation id, never an aci; nothing here names a
/// phone number or a peer identity.
public struct CameraSendRecipient: Identifiable, Equatable, Sendable {
    public let id: String
    /// The conversation's title, as the chat list shows it.
    public let title: String
    /// The number of members when this is a group chat, nil for a 1:1 chat.
    public let groupMembers: Int?

    public init(id: String, title: String, groupMembers: Int? = nil) {
        self.id = id
        self.title = title
        self.groupMembers = groupMembers
    }
}

/// What Send hands the shell: the capture, the trimmed caption (nil when blank), the picked chats in list order,
/// whether My story was picked, whether View once is on (MSGR-31.15-IOS: never together with My story) and whether HD
/// is on (MSGR-31.6-IOS).
public struct CameraSendRequest: Equatable, Sendable {
    public let capture: CameraCapture
    public let caption: String?
    public let conversationIDs: [String]
    public let myStory: Bool
    /// The recipient can open the capture once, then it is gone (MSGR-5.5-IOS's view-once path).
    public let viewOnce: Bool
    /// HD: the original resolution is sent; off, the standard size (2048 px photos, 1280 × 720 video).
    public let hd: Bool

    public init(
        capture: CameraCapture,
        caption: String?,
        conversationIDs: [String],
        myStory: Bool,
        viewOnce: Bool,
        hd: Bool
    ) {
        self.capture = capture
        self.caption = caption
        self.conversationIDs = conversationIDs
        self.myStory = myStory
        self.viewOnce = viewOnce
        self.hd = hd
    }
}

/// What a finished camera send reports back to the review (MSGR-31.14-IOS), as plain data: whether the My story post
/// failed. A failed story post stores no row, so nothing else would keep a trace of it.
public struct CameraSendResult: Equatable, Sendable {
    /// True when My story was picked and its post failed.
    public let storyFailed: Bool

    public let chatFailed: Bool

    public init(storyFailed: Bool = false, chatFailed: Bool = false) {
        self.storyFailed = storyFailed
        self.chatFailed = chatFailed
    }
}

public enum CameraMediaSendUpdate: Equatable, Sendable {
    case sending(kind: CameraCaptureKind, to: String?)
    case finished
    case failed
}

public typealias CameraMediaSendObserver = @MainActor @Sendable (CameraMediaSendUpdate) -> Void

/// The review's data-only seams (MSGR-31.14-IOS): MsgrCameraFeature links only MsgrCore and MsgrDesign, so the shell
/// fills these with the stored conversation picker data and MsgrProtocol's ONE capture send pipeline
/// (`MessageSender.sendCaptureToMany`). Search never calls a seam: it filters the snapshot `recipients` returned, so it
/// can never reach the network.
public struct CameraSendSeams: Sendable {
    public let recipients: @Sendable () async throws -> [CameraSendRecipient]
    /// Strips, uploads once and sends; returns once every upload and message finished (a failed chat keeps its retry
    /// state in that conversation). Throws when the send could not finish — the one upload failed, every picked chat
    /// keeping its message in the retry state. On a throw, or a result whose `storyFailed` is set (the My story post
    /// failed and stored nothing), the review keeps the capture's file.
    public let send: @Sendable (CameraSendRequest) async throws -> CameraSendResult
    /// MSGR-31.6-IOS: whether HD starts on — the server's `media.hdDefault` as the shell cached it at launch (on a
    /// failed fetch the cached value, with none off). Read synchronously once per review, when the model is built, so
    /// HD shows its state from the first frame; a tap overrides it for that send only and is never written back.
    public let hdDefault: @Sendable () -> Bool
    public let mediaSendUpdate: CameraMediaSendObserver?
    /// MSGR-31.8-IOS: Blur faces' detector — a photo's bytes in, the faces found out as unit rectangles of the upright
    /// picture (origin top-left). The default is the on-device Vision detector (`CameraFaceDetector.live`), the
    /// production behaviour: nothing it is given or returns leaves the process. The shell passes it explicitly, and
    /// only a DEBUG UI-test launch replaces it (`-msgr-ui-test-camera-faces`).
    public let detectFaces: @Sendable (Data) async throws -> [CGRect]

    public init(
        recipients: @escaping @Sendable () async throws -> [CameraSendRecipient],
        send: @escaping @Sendable (CameraSendRequest) async throws -> CameraSendResult,
        hdDefault: @escaping @Sendable () -> Bool,
        mediaSendUpdate: CameraMediaSendObserver? = nil,
        detectFaces: @escaping @Sendable (Data) async throws -> [CGRect] = CameraFaceDetector.live
    ) {
        self.recipients = recipients
        self.send = send
        self.hdDefault = hdDefault
        self.mediaSendUpdate = mediaSendUpdate
        self.detectFaces = detectFaces
    }
}
