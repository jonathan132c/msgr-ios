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

/// What Send hands the shell: the capture, the trimmed caption (nil when blank), the picked chats in list order and
/// whether My story was picked.
public struct CameraSendRequest: Equatable, Sendable {
    public let capture: CameraCapture
    public let caption: String?
    public let conversationIDs: [String]
    public let myStory: Bool

    public init(capture: CameraCapture, caption: String?, conversationIDs: [String], myStory: Bool) {
        self.capture = capture
        self.caption = caption
        self.conversationIDs = conversationIDs
        self.myStory = myStory
    }
}

/// The review's data-only seams (MSGR-31.14-IOS): MsgrCameraFeature links only MsgrCore and MsgrDesign, so the shell
/// fills these with the stored conversation picker data and MsgrProtocol's ONE capture send pipeline
/// (`MessageSender.sendCaptureToMany`). Search never calls a seam: it filters the snapshot `recipients` returned, so it
/// can never reach the network.
public struct CameraSendSeams: Sendable {
    public let recipients: @Sendable () async throws -> [CameraSendRecipient]
    /// Strips, uploads once and sends; returns once every upload and message finished (a failed chat keeps its retry
    /// state in that conversation). Throws when the send could not finish — the one upload failed, every picked chat
    /// keeping its message in the retry state — and the review then keeps the capture's file.
    public let send: @Sendable (CameraSendRequest) async throws -> Void

    public init(
        recipients: @escaping @Sendable () async throws -> [CameraSendRecipient],
        send: @escaping @Sendable (CameraSendRequest) async throws -> Void
    ) {
        self.recipients = recipients
        self.send = send
    }
}
