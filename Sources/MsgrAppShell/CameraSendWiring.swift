import Foundation
import MsgrAPI
import MsgrCameraFeature
import MsgrProtocol
import MsgrStorage

extension CameraWiring {
    /// MSGR-31.14-IOS: the review's seams for the registered account of this launch's environment.
    static func sendSeams(environment: AppEnvironment = .launch) -> CameraSendSeams {
        var credential: DeviceCredential?
        if case let .registered(registered) = environment.launchState() {
            credential = registered
        }
        return environment.makeCameraSendSeams(credential: credential)
    }
}

extension AppEnvironment {
    /// The camera review's seams (MSGR-31.14-IOS) for `credential`'s account. Recipients are the conversation picker's
    /// data (MSGR-28.4-IOS `ConversationStore.shareTargets`: accepted, unblocked chats, ids and titles only) read from
    /// the shared database; Send goes through ONE lazily built `MessageSender` (`storyMessageSender`, the story sends'
    /// construction) and its `sendCaptureToMany` — the single capture send pipeline. A DEBUG UI-test launch lists the
    /// seeded chats the same way but never sends (no network); without a credential Send throws.
    func makeCameraSendSeams(credential: DeviceCredential?, client: MsgrClient? = nil) -> CameraSendSeams {
        let database = database
        let sender = CameraCaptureSender(
            resolve: storyMessageSender(credential: credential, client: client),
            makeGroups: { try GroupStore(database: database.database()) }
        )
        return CameraSendSeams(
            recipients: {
                try CameraCaptureSender.recipients(
                    conversations: ConversationStore(database: database.database()),
                    groups: GroupStore(database: database.database())
                )
            },
            send: { request in try await sender.send(request) }
        )
    }
}

/// Why a camera send could not start (no registered account to send as).
enum CameraSendFailure: Error, Equatable {
    case unavailable
}

/// The review's Send over ONE lazily built `MessageSender` (MSGR-31.14-IOS): the capture's bytes (held in memory, so
/// the sheet may close and delete its file at once) go to `sendCaptureToMany` — strip, one upload, one message per
/// picked chat, My story through the story send path. Nothing here logs: no capture byte, caption or recipient ever
/// reaches a log or analytics sink.
actor CameraCaptureSender {
    private let resolve: (@Sendable () throws -> MessageSender)?
    private let makeGroups: @Sendable () throws -> GroupStore
    private var sender: MessageSender?

    init(resolve: (@Sendable () throws -> MessageSender)?, makeGroups: @escaping @Sendable () throws -> GroupStore) {
        self.resolve = resolve
        self.makeGroups = makeGroups
    }

    @discardableResult
    func send(_ request: CameraSendRequest) async throws -> CaptureSendOutcome? {
        #if DEBUG
            if resolve == nil, UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        let sender = try current()
        return try await sender.sendCaptureToMany(
            Self.source(request.capture),
            caption: request.caption,
            conversationIDs: request.conversationIDs,
            myStory: request.myStory,
            groups: makeGroups()
        )
    }

    /// The capture as the attachment path's source: never view-once, no file name (the photo is re-encoded as a JPEG
    /// and the clip re-muxed whatever they were). No duration: the send path measures a clip's length while stripping
    /// it, and the My story leg checks that measured length.
    static func source(_ capture: CameraCapture) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: .data(capture.data),
            contentType: capture.kind.contentType,
            fileName: nil,
            durationMs: nil,
            viewOnce: false
        )
    }

    /// The Send to sheet's chats, in the chat list's order: ids, titles ("Unknown" when none) and a group's member
    /// count — never an aci.
    static func recipients(conversations: ConversationStore, groups: GroupStore) throws -> [CameraSendRecipient] {
        try conversations.shareTargets().map { target in
            let group = try groups.group(conversationID: target.id)
            let title = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return CameraSendRecipient(
                id: target.id,
                title: title.isEmpty ? "Unknown" : title,
                groupMembers: group.map { $0.members.filter { $0.role != .pending }.count }
            )
        }
    }

    private func current() throws -> MessageSender {
        if let sender {
            return sender
        }
        guard let resolve else { throw CameraSendFailure.unavailable }
        let built = try resolve()
        sender = built
        return built
    }
}
