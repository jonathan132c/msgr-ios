import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrStorage

/// The conversation screen's messaging over the real pipeline: MsgrProtocol's `MessageSender` and
/// `ReadReceiptCoordinator` on the shared encrypted database, an authenticated `MsgrClient` for this device's
/// credential, and the persisted privacy preferences (`preferences`, the shell's `PrivacyPreferencesCache` reader —
/// deliberately no default, so every caller must wire the stored choice, MSGR-4.8-IOS). Attachments (MSGR-5.5-IOS) go
/// through the same `MessageSender` (`sendAttachment`) with the shell's `transport` and `attachmentStore`, and
/// `AttachmentDownloader` fetches the conversation's pending files (sharing `downloadClaims` with delivery's, so the
/// two never fetch the same file at once); a `MessageSendFailure` is mapped to the feature's
/// `AttachmentSendRefusal`, so the screen never sees a protocol error.
///
/// Built lazily, on the first call, so opening the screen never opens the database or touches the network by itself; a
/// failure to open is thrown to the caller and retried on the next call. An actor, so the parts are built once. Nothing
/// here logs, and no error it throws carries a body or an aci.
///
/// MSGR-5.7-IOS: reactions, edits and pins go through `MessageSender`; Accept, Block, Unblock and Report through
/// MsgrProtocol's `ConversationRequestActions` over the same authenticated client (Report sends only the block `PUT`;
/// the rest stays on the device). Typing goes through the conversation-gated `sendTyping`, so nothing reaches a pending
/// request or a blocked peer. The screen never passes an aci: every peer is resolved here from the conversation id.
///
/// MSGR-6.3-IOS: the same actor is the conversation's `GroupManaging` (LiveConversationMessaging+Groups), so a group's
/// sends, key distribution and roster changes share ONE `MessageSender`; a group conversation's texts and timer go
/// through the group path (`GroupManager.sendText`, `GroupManager.update`); MSGR-22.2-IOS: so does its typing
/// (`MessageSender.sendGroupTyping`, no roster refresh per signal).
///
/// MSGR-20.2-IOS: a composer send that was ACCEPTED — `sendText` (1:1, Note to Self or group) or `sendAttachment`
/// returned without throwing — plays the outgoing cue exactly once through `sounds` (the process's ONE
/// `MessageSounds`, `AppEnvironment.makeMessageSounds(setting:)`, silent while MSGR-20.5-IOS's In-app sounds is off).
/// A refused send, an edit, a reaction, a pin, typing, a timer
/// change and every later delivery or read receipt play nothing. The cue carries no message data and nothing logs.
///
/// MSGR-28.1-IOS: the same accepted sends — and only those — donate their conversation through `donations` (the live
/// `IntentConversationDonor` on iOS), so iOS can suggest it in the share sheet: the opaque conversation id and its
/// title, and only for a conversation the share extension would list (`ConversationStore.shareTargets`: accepted, not
/// blocked), so every suggestion resolves there. Never an aci, a number or the message.
actor LiveConversationMessaging: ConversationMessaging {
    struct Parts {
        let identities: MsgrSignalProtocolStore
        let messages: MessageStore
        let sender: MessageSender
        let receipts: ReadReceiptCoordinator
        let requests: ConversationRequestActions
        let groups: GroupStore
        let manager: GroupManager
        let downloader: AttachmentDownloader
        /// Add members' Recent chats and blocked peers (MSGR-6.5-IOS).
        let conversations: ConversationStore
        /// Add members: where an added contact's chosen address-book name is kept (MSGR-2.12-IOS).
        let peers: PeerProfileStore
    }

    private let database: LaunchDatabase
    private let keychain: any KeychainStoring
    let baseURL: URL
    let credential: DeviceCredential
    let preferences: @Sendable () -> PrivacyPreferences
    /// The sender's Generate preview fetch (MSGR-5.13-IOS; `LiveConversationMessaging+LinkPreview`). Deliberately no
    /// default: every caller wires the process's one fetcher (or a test's counting fake).
    let linkMetadata: any LinkMetadataFetching
    /// The in-app cue player an accepted send plays `playOutgoing` on (MSGR-20.2-IOS); nil plays nothing (macOS).
    /// Deliberately no default: every caller wires the process's one player (or a test's recording fake).
    private let sounds: @MainActor @Sendable () -> (any MessageSounding)?
    /// Where an accepted send donates its conversation (MSGR-28.1-IOS); nil donates nothing (macOS, UI tests).
    /// Deliberately no default: every caller wires the live donor (or a test's recording fake).
    private let donations: (any ConversationDonating)?
    private let profiles: ProfileHub?
    private let transport: any AttachmentObjectTransport
    private let attachmentStore: EncryptedAttachmentStore
    private let downloadClaims: AttachmentDownloadClaims
    private let session: URLSession
    private var parts: Parts?
    /// Add members' Contacts permission flow and discovery (MSGR-2.9-IOS's seam); nil where there is no address book.
    let contactDiscovery: (any ContactDiscovering)?
    /// Opens the Settings app (Add members' Find contacts when Contacts is denied).
    let openSettings: @MainActor @Sendable () -> Void
    /// Add members' opaque handles, both ways (MSGR-6.5-IOS): the screen only ever sees the handle.
    var memberHandles = AddMemberHandles()

    /// `profiles` (MSGR-2.9-IOS) supplies the profile key every outgoing text carries and refreshes a stale peer
    /// profile when the conversation opens; nil sends without a key.
    init(
        database: LaunchDatabase,
        keychain: any KeychainStoring,
        baseURL: URL,
        credential: DeviceCredential,
        preferences: @escaping @Sendable () -> PrivacyPreferences,
        linkMetadata: any LinkMetadataFetching,
        sounds: @escaping @MainActor @Sendable () -> (any MessageSounding)?,
        donations: (any ConversationDonating)?,
        profiles: ProfileHub? = nil,
        transport: any AttachmentObjectTransport,
        attachmentStore: EncryptedAttachmentStore,
        downloadClaims: AttachmentDownloadClaims,
        session: URLSession = .shared,
        contactDiscovery: (any ContactDiscovering)? = nil,
        openSettings: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.contactDiscovery = contactDiscovery
        self.openSettings = openSettings
        self.database = database
        self.keychain = keychain
        self.baseURL = baseURL
        self.credential = credential
        self.preferences = preferences
        self.linkMetadata = linkMetadata
        self.sounds = sounds
        self.donations = donations
        self.profiles = profiles
        self.transport = transport
        self.attachmentStore = attachmentStore
        self.downloadClaims = downloadClaims
        self.session = session
    }

    func conversationOpened(conversationID: String) async {
        // MSGR-33.10-IOS: a member learns an admin's screenshot-requirement change (a group has no push for it) when
        // the conversation opens; best effort (offline keeps the stored flag).
        if let parts = try? resolve(), let group = try? parts.groups.group(conversationID: conversationID) {
            _ = try? await parts.manager.refresh(groupID: group.id)
        }
        guard let refresher = try? profiles?.parts(for: credential).refresher else { return }
        await refresher.refresh(conversationID: conversationID, ifOlderThan: ProfileHub.staleAfter)
    }

    func sendText(
        conversationID: String,
        body: String,
        quoteMessageID: String?,
        linkPreview: LinkPreviewDraft?,
        messageID: String?
    ) async throws {
        let parts = try resolve()
        if try parts.groups.group(conversationID: conversationID) != nil {
            // Refreshes the roster first, so a member removed (or gone) elsewhere gets no sender key. A group text
            // carries no link preview (MSGR-5.13-IOS covers 1:1 chats).
            try await parts.manager.sendText(conversationID: conversationID, body: body, messageID: messageID)
            await playOutgoing()
            await donate(conversationID: conversationID)
            return
        }
        try await parts.sender.sendText(
            conversationID: conversationID,
            body: body,
            quoteMessageID: quoteMessageID,
            linkPreview: outgoingLinkPreview(linkPreview),
            messageID: messageID
        )
        await playOutgoing()
        await donate(conversationID: conversationID)
    }

    /// MSGR-20.2-IOS: the one outgoing cue of an accepted send. Called only after the send returned, so a refused send
    /// (a throw) never reaches it; nothing about the message crosses the seam.
    private func playOutgoing() async {
        await sounds()?.playOutgoing()
    }

    func conversationViewed(conversationID: String) async throws {
        try await resolve().receipts.conversationViewed(conversationID: conversationID)
    }

    /// MSGR-22.2-IOS: a group conversation's typing goes through the group send path (`sendGroupTyping`, carrying the
    /// group's id), the same branch as its texts; a direct one stays 1:1. Typing never plays a cue.
    ///
    /// MSGR-11.167-IOS: a group text no longer waits for this path — `ConversationModel.send()` starts the send's
    /// `stopped` on its own task and hands the text to `sendText` at once — and a group typing hands out no key
    /// material ahead of its batch (`sendGroupTyping`; only its single 409 / 410 retry, like a text's, gives
    /// the devices the relay named a session and this device's distribution message), so a stop in flight costs
    /// the text nothing.
    func sendTyping(_ action: TypingAction, conversationID: String) async throws {
        let parts = try resolve()
        if try parts.groups.group(conversationID: conversationID) != nil {
            try await parts.sender.sendGroupTyping(action, conversationID: conversationID, groups: parts.groups)
            return
        }
        try await parts.sender.sendTyping(action, conversationID: conversationID)
    }

    func resetSecureSession(conversationID: String) async throws {
        try await resolve().sender.resetSecureSession(conversationID: conversationID)
    }

    func sendReaction(conversationID: String, messageID: String, emoji: String, remove: Bool) async throws {
        try await resolve().sender.sendReaction(
            conversationID: conversationID,
            messageID: messageID,
            emoji: emoji,
            remove: remove
        )
    }

    func sendEdit(conversationID: String, messageID: String, body: String) async throws {
        try await resolve().sender.sendEdit(conversationID: conversationID, messageID: messageID, body: body)
    }

    func sendPin(conversationID: String, messageID: String, unpin: Bool) async throws {
        try await resolve().sender.sendPin(conversationID: conversationID, messageID: messageID, unpin: unpin)
    }

    func acceptRequest(conversationID: String) async throws {
        try await resolve().requests.accept(conversationID: conversationID)
    }

    func unblock(conversationID: String) async throws {
        try await resolve().requests.unblock(conversationID: conversationID)
    }

    /// MSGR-6.12-IOS: a group conversation's file goes through the group path (`GroupManager.sendAttachment`: roster
    /// refresh, one upload, one group batch) — the same branch as its texts; a direct one stays 1:1. The share inbox's
    /// image reaches this same call, so it inherits the branch.
    func sendAttachment(conversationID: String, draft: AttachmentDraft) async throws {
        let parts: Parts
        let isGroup: Bool
        do {
            parts = try resolve()
            isGroup = try parts.groups.group(conversationID: conversationID) != nil
        } catch {
            throw AttachmentSendRefusal.failed
        }
        do throws(MessageSendFailure) {
            if isGroup {
                try await parts.manager.sendAttachment(conversationID: conversationID, source: Self.source(draft))
            } else {
                try await parts.sender.sendAttachment(conversationID: conversationID, source: Self.source(draft))
            }
        } catch {
            throw Self.refusal(error)
        }
        await playOutgoing()
        await donate(conversationID: conversationID)
    }

    /// MSGR-18.2-IOS: Mute notifications is a local flag; nothing is sent.
    func setMuted(conversationID: String, muted: Bool) async throws {
        try resolve().messages.setMuted(muted, conversationID: conversationID)
    }

    /// MSGR-18.5-IOS: the nickname is stored, the conversation retitled and the change queued in ONE transaction;
    /// delivery's `AccountStatePublisher` sends it to this account's other devices only (`nicknameSync`).
    func setNickname(conversationID: String, nickname: String?) async throws {
        try NicknameWrite.store(nickname, conversationID: conversationID, peers: resolve().peers)
    }

    /// MSGR-29.2-IOS: the chat background is stripped of its metadata and kept in the encrypted store; nothing is sent.
    func setChatBackground(conversationID: String, photoURL: URL?) async throws {
        try await ChatBackgroundWrite.store(photoURL, conversationID: conversationID, messages: resolve().messages)
    }

    func fetchPendingAttachments(conversationID: String) async {
        guard let downloader = try? resolve().downloader else { return }
        await downloader.downloadPending(conversationID: conversationID)
    }

    func retryAttachment(conversationID: String, messageID: String, position: Int) async {
        guard let parts = try? resolve(),
              let snapshot = try? parts.messages.snapshot(conversationID: conversationID),
              snapshot.messages.contains(where: { $0.id == messageID })
        else { return }
        await parts.downloader.retryPending(messageID: messageID, position: position)
    }

    func setTimer(conversationID: String, seconds: Int) async throws {
        let parts = try resolve()
        if try parts.groups.group(conversationID: conversationID) != nil {
            try await setTimer(seconds: seconds, conversationID: conversationID)
            return
        }
        try await parts.sender.sendTimerUpdate(conversationID: conversationID, seconds: seconds)
    }

    /// Voice call (MSGR-8.3-IOS): placed through the process's call presentation, which resolves the peer from the
    /// conversation (accepted, unblocked, 1:1 only) and shows the call screen.
    func startVoiceCall(conversationID: String) async throws {
        guard let calls = await MainActor.run(body: { CallPresentation.current }) else {
            throw CallStartFailure.peerConnectionFailed
        }
        try await calls.startVoiceCall(conversationID: conversationID)
    }

    /// Video call (MSGR-8.4-IOS): the same presentation and coordinator, with video.
    func startVideoCall(conversationID: String) async throws {
        guard let calls = await MainActor.run(body: { CallPresentation.current }) else {
            throw CallStartFailure.peerConnectionFailed
        }
        try await calls.startVideoCall(conversationID: conversationID)
    }

    func resolve() throws -> Parts {
        if let parts {
            return parts
        }
        let opened = try database.database()
        // Report (MSGR-5.7-IOS) deletes the conversation's messages; their stored attachment files go with them.
        let messages = MessageStore(
            database: opened,
            attachmentFiles: EncryptedAttachmentFileRemover(store: attachmentStore)
        )
        let profiles = profiles
        let credential = credential
        let client = MsgrClient(baseURL: baseURL, credential: credential, session: session)
        let identities = MsgrSignalProtocolStore(database: opened, keychain: keychain)
        let sender = MessageSender(
            store: identities,
            messages: messages,
            client: client,
            preferences: preferences,
            localProfileKey: { profiles?.localProfileKey(for: credential) },
            transport: transport,
            attachmentStore: attachmentStore
        )
        let groups = GroupStore(database: opened)
        let built = Parts(
            identities: identities,
            messages: messages,
            sender: sender,
            receipts: ReadReceiptCoordinator(messages: messages, sender: sender),
            requests: ConversationRequestActions(
                client: client,
                messages: messages,
                conversations: ConversationStore(database: opened),
                sender: sender
            ),
            groups: groups,
            manager: Self.groupManager(groups: groups, sender: sender, client: client, messages: messages),
            downloader: AttachmentDownloader(
                messages: messages,
                client: client,
                transport: transport,
                store: attachmentStore,
                claims: downloadClaims
            ),
            conversations: ConversationStore(database: opened),
            peers: PeerProfileStore(database: opened)
        )
        parts = built
        return built
    }
}

extension LiveConversationMessaging {
    /// MSGR-28.1-IOS: the one donation of an accepted send, on the same footing as `playOutgoing` (never reached by a
    /// refused send). Only a conversation the share extension would list is donated, with its trimmed title; a store
    /// that cannot be read donates nothing. MSGR-11.209-IOS: one row read (`shareTarget(id:)`), not every share target.
    private func donate(conversationID: String) async {
        guard let donations,
              let target = try? resolve().conversations.shareTarget(id: conversationID)
        else { return }
        let title = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        await donations.donate(ConversationDonation(conversationID: conversationID, title: title.isEmpty ? nil : title))
    }

    /// MSGR-11.209-IOS: a successful Block withdraws the conversation's share-sheet donations (`removeDonations`,
    /// called only after the server's 2xx); a refused one keeps them.
    func block(conversationID: String) async throws {
        try await resolve().requests.block(conversationID: conversationID)
        await donations?.removeDonations(conversationID: conversationID)
    }

    /// MSGR-11.209-IOS: like Block, a successful Report withdraws the conversation's share-sheet donations.
    func report(conversationID: String) async throws {
        try await resolve().requests.report(conversationID: conversationID)
        await donations?.removeDonations(conversationID: conversationID)
    }
}

extension LiveConversationMessaging {
    /// What a send failure means on screen: too large, rate-limited, or not sent.
    static func refusal(_ failure: MessageSendFailure) -> AttachmentSendRefusal {
        switch failure {
        case .attachmentTooLarge: .tooLarge
        case let .rateLimited(retryAfter): .rateLimited(retryAfter: retryAfter)
        default: .failed
        }
    }
}

extension LiveConversationMessaging {
    /// The protocol layer's source for a screen draft.
    static func source(_ draft: AttachmentDraft) -> OutgoingAttachmentSource {
        let content: OutgoingAttachmentSource.Content = switch draft.content {
        case let .data(data): .data(data)
        case let .file(url): .file(url)
        }
        return OutgoingAttachmentSource(
            content: content,
            contentType: draft.contentType,
            fileName: draft.fileName,
            durationMs: draft.durationMs,
            viewOnce: draft.viewOnce,
            isExpiringVideo: draft.isExpiringVideo
        )
    }
}
