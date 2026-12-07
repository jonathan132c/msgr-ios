import Foundation
import MsgrAPI
import MsgrCameraFeature
import MsgrProtocol
import MsgrStorage

extension CameraWiring {
    /// MSGR-31.14-IOS: the review's seams for the registered account of this launch's environment. The account is
    /// read (its Keychain items) only when Send first builds the sender — never when the camera opens.
    static func sendSeams(environment: AppEnvironment = .launch) -> CameraSendSeams {
        environment.makeCameraSendSeams(hdDefaults: environment.hdDefaultMemo) {
            if case let .registered(registered) = environment.launchState() {
                return registered
            }
            return nil
        }
    }
}

extension AppEnvironment {
    /// The camera review's seams (MSGR-31.14-IOS) for the account `credential` names. Recipients are the conversation
    /// picker's data (MSGR-28.4-IOS `ConversationStore.shareTargets`: accepted, unblocked chats, ids and titles only)
    /// read from the shared database; Send goes through ONE lazily built `MessageSender` (`storyMessageSender`, the
    /// story sends' construction) and its `sendCaptureToMany` — the single capture send pipeline. `credential` is
    /// called only when Send first builds that sender, never when the review opens. A DEBUG UI-test launch lists the
    /// seeded chats the same way but never sends (no network); without a credential Send throws.
    ///
    /// MSGR-31.6-IOS: HD starts at `hdDefaults`' cached server default (`CameraHDDefault.resolve`: off with none), and
    /// the request's `hd` reaches `sendCaptureToMany`.
    func makeCameraSendSeams(
        client: MsgrClient? = nil,
        hdDefaults: any HDDefaultStoring,
        credential: @escaping @MainActor @Sendable () -> DeviceCredential?
    ) -> CameraSendSeams {
        let database = database
        let sender = CameraCaptureSender(
            resolve: cameraMessageSender(credential: credential, client: client),
            makeGroups: { try GroupStore(database: database.database()) }
        )
        return CameraSendSeams(
            recipients: {
                try CameraCaptureSender.recipients(
                    conversations: ConversationStore(database: database.database()),
                    groups: GroupStore(database: database.database())
                )
            },
            send: { request in try await sender.send(request) },
            hdDefault: { CameraHDDefault.resolve(hdDefaults) }
        )
    }

    /// The camera's sender factory: nil in a DEBUG UI-test launch (the `storyMessageSender` rule), else one that reads
    /// the credential when called and throws `.unavailable` without one.
    private func cameraMessageSender(
        credential: @escaping @MainActor @Sendable () -> DeviceCredential?,
        client: MsgrClient?
    ) -> (@Sendable () async throws -> MessageSender)? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        let environment = self
        return {
            let account = await credential()
            guard let make = environment.storyMessageSender(credential: account, client: client) else {
                throw CameraSendFailure.unavailable
            }
            return try make()
        }
    }
}

/// Why a camera send could not start (no registered account to send as).
enum CameraSendFailure: Error, Equatable {
    case unavailable
}

/// The review's Send over ONE lazily built `MessageSender` (MSGR-31.14-IOS): the capture (a photo's bytes from
/// memory, a clip from its file, which `CameraSendModel` marks in flight with `CameraCaptureStore.beginSending`, so
/// no camera session's close deletes it before this send returns) goes to `sendCaptureToMany`: strip (at the original
/// resolution when the review's HD is on), one upload, one message per picked chat, My story through the story send
/// path. Nothing here logs: no capture byte,
/// caption or recipient ever reaches a log or analytics sink.
actor CameraCaptureSender {
    private let resolve: (@Sendable () async throws -> MessageSender)?
    private let makeGroups: @Sendable () throws -> GroupStore
    private var sender: MessageSender?

    init(
        resolve: (@Sendable () async throws -> MessageSender)?,
        makeGroups: @escaping @Sendable () throws -> GroupStore
    ) {
        self.resolve = resolve
        self.makeGroups = makeGroups
    }

    /// Sends the capture and reports a failed My story post (`storyFailed`), so the review keeps the capture's file.
    func send(_ request: CameraSendRequest) async throws -> CameraSendResult {
        #if DEBUG
            if resolve == nil, UITestLaunchMode.isActive() {
                return CameraSendResult()
            }
        #endif
        let sender = try await current()
        let outcome = try await sender.sendCaptureToMany(
            Self.source(request.capture, viewOnce: request.viewOnce),
            caption: request.caption,
            conversationIDs: request.conversationIDs,
            myStory: request.myStory,
            hd: request.hd,
            groups: makeGroups()
        )
        return CameraSendResult(storyFailed: outcome.storyFailed)
    }

    /// The capture as the attachment path's source: view once as the review's toggle says (MSGR-31.15-IOS), no file
    /// name (the photo is re-encoded as a JPEG and the clip re-muxed whatever they were). No duration: the send path
    /// measures a clip's length while stripping it, and the My story leg checks that measured length. A clip is sent
    /// from its file (MSGR-31.4-IOS keeps a clip on disk only, so its `data` is empty).
    static func source(_ capture: CameraCapture, viewOnce: Bool) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: capture.kind == .photo ? .data(capture.data) : .file(capture.fileURL),
            contentType: capture.kind.contentType,
            fileName: nil,
            durationMs: nil,
            viewOnce: viewOnce
        )
    }

    /// The Send to sheet's chats, in the chat list's order: ids, titles ("Unknown" when none) and a group's member
    /// count — never an aci. Two reads whatever the number of chats: the targets, then every group's non-pending
    /// member count at once (MSGR-11.223-IOS; never one roster load per chat).
    static func recipients(conversations: ConversationStore, groups: GroupStore) throws -> [CameraSendRecipient] {
        let targets = try conversations.shareTargets()
        let memberCounts = try groups.memberCountsByConversation()
        return targets.map { target in
            let title = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return CameraSendRecipient(
                id: target.id,
                title: title.isEmpty ? "Unknown" : title,
                groupMembers: memberCounts[target.id]
            )
        }
    }

    private func current() async throws -> MessageSender {
        if let sender {
            return sender
        }
        guard let resolve else { throw CameraSendFailure.unavailable }
        let built = try await resolve()
        // A send that resolved meanwhile (actor reentrancy across the await) keeps the ONE sender it stored.
        if let sender {
            return sender
        }
        sender = built
        return built
    }
}
