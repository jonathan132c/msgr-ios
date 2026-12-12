#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrProtocol
    import MsgrStorage

    /// Local storage-backed sends for the scrolling UI regressions (`-msgr-ui-test-scroll`, with
    /// `-msgr-ui-test-chats conversation`); never built in Release.
    ///
    /// A UI-test launch builds no DeliveryModel (no socket, no push), so MSGR-4.11-IOS's receive cases are driven
    /// through the composer with two reserved bodies: `/receive <text>` stores `<text>` as an INCOMING message of the
    /// open conversation, and `/receive-other <text>` as an incoming message of the second seeded conversation
    /// (`otherConversationID`). Both are written through `ConversationStore`, the same store the live receive path
    /// writes to, so the screen sees them through the same conversation observation. Any other body is stored as a
    /// sent outgoing message. In the mixed history (`-msgr-ui-test-scroll mixed`) `/receive <text>` goes through
    /// `MessageStore.apply` instead, which also clears the peer's typing state in the same transaction
    /// (MSGR-21.2-IOS: the typing row fades out before the received bubble). These sends stay SILENT: the outgoing
    /// cue (MSGR-20.2-IOS) belongs to the live pipeline only, and a UI-test launch builds no live player.
    struct UITestConversationMessaging: ConversationMessaging {
        let database: LaunchDatabase
        /// The launch's throwaway encrypted attachment store: a sent card's thumbnail is sealed into it
        /// (MSGR-5.13-IOS, `UITestConversationMessaging+LinkPreview`).
        var attachmentStore: EncryptedAttachmentStore?
        let encryptedPreviewRelay = EncryptedPreviewUITestRelay()

        /// How many history messages the scroll fixture adds after the artboard chat: at least 80 (MSGR-4.12-IOS),
        /// `scroll-history-0` the oldest and `scroll-history-83` the newest.
        static let historyCount = 84
        /// The second plain-history conversation, used by main's receive-flow regressions.
        static let otherConversationID = "scroll-other"
        static let otherTitle = "Scroll Other"
        /// A fixture-only address; it never reaches the screen.
        static let otherAci = "4d7c2b1a-9e8f-4a6b-8c5d-3e2f1a0b9c8d"
        static let otherSeedBody = "Other conversation seed"
        /// Reserved receive commands remain available alongside the mixed-history events.
        static let receivePrefix = "/receive "
        static let receiveOtherPrefix = "/receive-other "

        /// The scrolling regressions' launch (`-msgr-ui-test-scroll`) and the link-preview launch
        /// (`-msgr-ui-test-link-preview`, MSGR-5.13-IOS) send through local storage.
        static var isActive: Bool {
            UITestLaunchMode.isActive()
                && (ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-scroll") || linkPreviewMode != nil)
        }

        /// Whether the scroll fixture's history is seeded (only with `-msgr-ui-test-scroll`).
        static var seedsScrollHistory: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-scroll")
        }

        /// `-msgr-ui-test-scroll mixed` (MSGR-4.13-IOS): the relayout regressions' mixed-content history
        /// (`ConversationFixture.seedMixedHistory`) instead of the plain one; the bare argument is unchanged.
        static var isMixed: Bool {
            isActive && mode(arguments: ProcessInfo.processInfo.arguments) == "mixed"
        }

        /// `-msgr-ui-test-scroll images` (MSGR-4.29-IOS): the plain history with stored photos among its newest rows,
        /// which size in asynchronously after the open's follow (`UITestConversationMessaging+ScrollImages`).
        static var isImages: Bool {
            isActive && mode(arguments: ProcessInfo.processInfo.arguments) == "images"
        }

        /// The word after `-msgr-ui-test-scroll`, or nil when it is last or followed by another argument.
        static func mode(arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: "-msgr-ui-test-scroll"), arguments.indices.contains(index + 1)
            else { return nil }
            let next = arguments[index + 1]
            return next.hasPrefix("-") ? nil : next
        }

        /// What a mixed-history send of exactly this text does instead of sending (MSGR-4.13-IOS): the regressions'
        /// in-place list changes, driven from the composer so the test decides when each one happens.
        enum Event: String {
            /// Mara starts typing on the fixture clock; the model's real timer expires it after 15 seconds.
            case typing = "ui-test-event typing"
            /// Mara stops typing: the row goes, by the same snapshot path as a peer's `stopped`.
            case typingStopped = "ui-test-event typing-stop"
            /// The pending outgoing history row becomes Sent.
            case status = "ui-test-event status"
            /// Every pending placeholder becomes a real locally sealed photo, changing its rendered height.
            case attachment = "ui-test-event attachment"
        }

        /// Seeds `historyCount` incoming messages of one to four lines (index % 4 + 1), so rows have mixed heights.
        /// Each body's first line is "Scroll history <index>". With `-msgr-ui-test-scroll mixed` it seeds the
        /// mixed-content history instead; with `-msgr-ui-test-scroll images` (MSGR-4.29-IOS) the same history with
        /// stored photos among its newest rows (`seedScrollImages`, sealed into `attachmentStore`).
        static func seed(
            _ database: MsgrDatabase,
            attachmentStore: EncryptedAttachmentStore? = nil
        ) throws(MsgrStorageError) {
            guard seedsScrollHistory else { return }
            let store = ConversationStore(database: database)
            if isMixed {
                try ConversationFixture.seedMixedHistory(
                    conversations: store,
                    messages: MessageStore(database: database),
                    calendar: UITestLaunchMode.fixtureCalendar
                )
                return
            }
            let start = Int64(
                ConversationFixture.artboardNow(calendar: UITestLaunchMode.fixtureCalendar).timeIntervalSince1970 * 1000
            )
            // The photos sort between history rows, so the images history spaces its timestamps out.
            let spacing: Int64 = isImages ? 2 : 1
            for index in 0 ..< historyCount {
                try store.insertMessage(NewMessage(
                    id: "scroll-history-\(index)", conversationID: ConversationFixture.conversationID,
                    timestamp: start + Int64(index) * spacing, body: body(index: index),
                    direction: .incoming
                ))
            }
            if isImages {
                try seedScrollImages(
                    messages: MessageStore(database: database), attachmentStore: attachmentStore, start: start
                )
            }
            try store.insertConversation(NewConversation(
                id: otherConversationID, kind: .direct, title: otherTitle, recipientAci: otherAci
            ))
            try store.insertMessage(NewMessage(
                id: "scroll-other-seed", conversationID: otherConversationID,
                timestamp: start - 60000, body: otherSeedBody, direction: .incoming
            ))
        }

        static func body(index: Int) -> String {
            let extra = (0 ..< index % 4).map { "line \($0 + 2) of message \(index)" }
            return (["Scroll history \(index)"] + extra).joined(separator: "\n")
        }

        /// Fixture commands store no outgoing row. Ordinary sends reserve the same identity the model publishes.
        func outgoingTextID(for body: String, linkPreview: LinkPreviewDraft?) -> String? {
            guard Self.linkPreviewMode == nil, linkPreview == nil, !body.hasPrefix(Self.receivePrefix),
                  !body.hasPrefix(Self.receiveOtherPrefix), !(Self.isMixed && Event(rawValue: body) != nil)
            else { return nil }
            return UUID().uuidString.lowercased()
        }

        func sendText(
            conversationID: String,
            body: String,
            quoteMessageID _: String?,
            linkPreview: LinkPreviewDraft?,
            messageID: String?
        ) async throws {
            if Self.linkPreviewMode != nil || linkPreview != nil {
                try await encryptedPreviewRelay.send(
                    body: body,
                    preview: linkPreview.map {
                        OutgoingLinkPreview(
                            url: $0.url.absoluteString,
                            title: $0.title,
                            description: $0.description,
                            image: nil
                        )
                    },
                    receiver: database.database(), peerAci: ConversationFixture.peerAci,
                    localAci: ConversationFixture.selfAci
                )
                return
            }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if body.hasPrefix(Self.receiveOtherPrefix) {
                let text = String(body.dropFirst(Self.receiveOtherPrefix.count))
                try receive(text, in: Self.otherConversationID, at: now)
                return
            }
            if body.hasPrefix(Self.receivePrefix) {
                let text = String(body.dropFirst(Self.receivePrefix.count))
                if Self.isMixed {
                    // MSGR-21.2-IOS: the mixed history raises the peer's typing row (`ui-test-event typing`), so its
                    // receive goes through the live receive path — one transaction stores the text AND clears the
                    // typing state, as a delivered envelope does.
                    try deliver(text)
                } else {
                    try receive(text, in: conversationID, at: now)
                }
                return
            }
            let store = try MessageStore(database: database.database())
            if Self.isMixed, let event = Event(rawValue: body) {
                try perform(event, conversationID: conversationID, store: store)
                return
            }
            let id = try store.insertOutgoingText(
                conversationID: conversationID,
                body: body,
                quote: nil,
                timestamp: now,
                linkPreview: storedLinkPreview(linkPreview, body: body),
                messageID: messageID
            ).id
            try store.markSent(messageID: id)
        }

        /// Stores `text` as the newest incoming message of `conversationID`, id `scroll-received-<ms>`.
        private func receive(_ text: String, in conversationID: String, at timestamp: Int64) throws {
            let store = try ConversationStore(database: database.database())
            try store.insertMessage(NewMessage(
                id: "scroll-received-\(timestamp)", conversationID: conversationID,
                timestamp: timestamp, body: text, direction: .incoming
            ))
        }

        /// Stores `text` as an incoming message from the fixture's peer through `MessageStore.apply` (the delivery
        /// path), stamped with the wall clock like `receive` so it sorts after the seeded history as the newest row.
        private func deliver(_ text: String) throws {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            try MessageStore(database: database.database()).apply(
                .text(timestamp: now, body: text, quote: nil),
                guid: "ui-test-receive-\(UUID().uuidString)",
                sourceAci: ConversationFixture.peerAci,
                sourceDeviceId: 1,
                receivedAt: now
            )
        }

        /// Applies one mixed-history `event` to the stored conversation, as the delivery path would.
        private func perform(
            _ event: Event,
            conversationID: String,
            store: MessageStore
        ) throws(MsgrStorageError) {
            let now = Int64(UITestConversationClock.now().timeIntervalSince1970 * 1000)
            switch event {
            case .typing, .typingStopped:
                try store.apply(
                    .typing(started: event == .typing),
                    guid: "ui-test-typing-\(UUID().uuidString)",
                    sourceAci: ConversationFixture.peerAci,
                    sourceDeviceId: 1,
                    receivedAt: now
                )
            case .status:
                let last = (0 ..< ConversationFixture.mixedHistoryCount).last {
                    ConversationFixture.MixedShape(index: $0) == .outgoingLine
                }
                if let last {
                    try store.markSent(messageID: ConversationFixture.mixedHistoryID(last))
                }
            case .attachment:
                for record in try store.pendingDownloads(conversationID: conversationID) {
                    guard let attachmentStore,
                          let file = try? attachmentStore.storeOutgoing(plaintext: UITestFixtureMedia.photo())
                    else { throw MsgrStorageError.writeFailed }
                    if try !store.markStored(messageID: record.messageID, position: record.position, file: file) {
                        try? attachmentStore.delete(fileID: file.fileID)
                    }
                }
            }
        }

        func conversationViewed(conversationID _: String) async throws {}
        func sendTyping(_: TypingAction, conversationID _: String) async throws {}
        func resetSecureSession(conversationID _: String) async throws {}
        func sendAttachment(conversationID _: String, draft _: AttachmentDraft) async throws {}
        func fetchPendingAttachments(conversationID _: String) async {}

        /// MSGR-18.2-IOS: what the live path stores once the change is made — the timer and its system row (the
        /// relay's `timerUpdate` is not sent), the block flag (as after the relay's 2xx) and the local muted flag —
        /// so the contact profile's rows follow the store exactly as they do live. Nothing leaves the device.
        func setTimer(conversationID: String, seconds: Int) async throws {
            try MessageStore(database: database.database()).setLocalTimer(
                conversationID: conversationID,
                seconds: seconds,
                timestamp: Int64(Date().timeIntervalSince1970 * 1000)
            )
        }

        func setMuted(conversationID: String, muted: Bool) async throws {
            try MessageStore(database: database.database()).setMuted(muted, conversationID: conversationID)
        }

        /// MSGR-33.10-IOS: the local write the live path makes (no policy document is sent: a UI-test launch never
        /// reaches a relay), so the contact profile's switch follows the store.
        func setScreenshotRequirement(_ on: Bool, conversationID: String) async throws {
            try MessageStore(database: database.database()).setOwnScreenshotRequirement(
                conversationID: conversationID,
                on: on,
                timestamp: Int64(Date().timeIntervalSince1970 * 1000)
            )
        }

        /// MSGR-29.2-IOS: the same stripped write the live messaging performs. MSGR-29.3-IOS: throws once, writing
        /// nothing, when `-msgr-ui-test-chat-background-outcome fail` armed it.
        func setChatBackground(conversationID: String, photoURL: URL?) async throws {
            if UITestChatBackgroundFailure.shared.take() {
                throw UITestChatBackgroundWriteFailed()
            }
            try await ChatBackgroundWrite.store(
                photoURL,
                conversationID: conversationID,
                messages: MessageStore(database: database.database())
            )
        }

        func block(conversationID: String) async throws {
            try ConversationStore(database: database.database()).setBlocked(true, conversationID: conversationID)
        }

        func unblock(conversationID: String) async throws {
            try ConversationStore(database: database.database()).setBlocked(false, conversationID: conversationID)
        }

        /// MSGR-5.24-IOS: what the live path stores once a reaction is sent — this account's own reaction, written
        /// through the same `recordOwnReaction` `MessageSender` uses — so a quick-reaction tap attaches the pill the
        /// screen observes. Nothing leaves the device.
        func sendReaction(
            conversationID _: String,
            messageID: String,
            emoji: String,
            remove: Bool
        ) async throws {
            try MessageStore(database: database.database()).recordOwnReaction(
                messageID: messageID,
                emoji: emoji,
                remove: remove,
                localAci: ConversationFixture.selfAci,
                at: Int64(Date().timeIntervalSince1970 * 1000)
            )
        }

        // MSGR-5.7-IOS: the scrolling regression exercises none of these; nothing leaves the device.
        func sendEdit(conversationID _: String, messageID _: String, body _: String) async throws {}
        func sendPin(conversationID _: String, messageID _: String, unpin _: Bool) async throws {}
        func acceptRequest(conversationID _: String) async throws {}
        func report(conversationID _: String) async throws {}
        /// MSGR-8.3-IOS: the fixture call presentation (`UITestCallFixture`); nothing leaves the device.
        func startVoiceCall(conversationID: String) async throws {
            guard let calls = await MainActor.run(body: { CallPresentation.current }) else { return }
            try await calls.startVoiceCall(conversationID: conversationID)
        }

        /// MSGR-8.4-IOS: the same fixture presentation, with video (scripted camera access, no capture device).
        func startVideoCall(conversationID: String) async throws {
            guard let calls = await MainActor.run(body: { CallPresentation.current }) else { return }
            try await calls.startVideoCall(conversationID: conversationID)
        }
    }
#endif
