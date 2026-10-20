#if DEBUG
    import Foundation
    import MsgrStorage

    /// DEBUG builds only: the Conversation artboard (design/msgr/Conversation.dc.html) as seed data, written through
    /// `ConversationStore` and `MessageStore` like any other writer. Shared by the XCTests and the
    /// `-msgr-ui-test-chats conversation` UI-test launch, so both assert against the same rows. Compiled out of
    /// Release.
    ///
    /// The direct conversation `mara-okafor` ("Mara Okafor", pinned, disappearing messages 1 week) holds, oldest
    /// first: the system row "You set disappearing messages to 1 week", the incoming "Did the draft agreement come
    /// through?" at 13:58 (read), the outgoing "Yes, reading it now. Sending notes tonight." at 14:02 quoting it
    /// (status read), and the incoming "Call me when you're free" at 14:06 (unread); Mara started typing at
    /// `artboardNow` (14:07). The artboard's pinned bar and reaction belong to other tickets and are not seeded; its
    /// view-once photo and voice note (MSGR-5.5-IOS) are seeded only by `seedAttachments` (the
    /// `-msgr-ui-test-chats conversation-attachments` launch).
    public enum ConversationFixture {
        /// The conversation's id (the same as the chat-list fixture's Mara row).
        public static let conversationID = "mara-okafor"
        /// Mara's (made-up) aci; it never reaches the screen.
        public static let peerAci = "8b0f5a7e-3c2d-4e61-9f8a-1d2c3b4a5e6f"
        public static let title = "Mara Okafor"
        public static let systemID = "mara-okafor-system"
        public static let questionID = "mara-okafor-1358"
        public static let replyID = "mara-okafor-1402"
        public static let callMeID = "mara-okafor-1406"
        /// The extra outgoing message the pinned variant adds (MSGR-5.7-IOS).
        public static let laterID = "mara-okafor-1407"
        public static let laterText = "Free at 6. Calling then."
        public static let editedReplyText = "Yes, reading it now. Sending notes at 9."
        /// This account's (made-up) aci in the fixture: the sender of its own reaction.
        public static let selfAci = "00000000-0000-4000-8000-000000000001"
        /// The artboard's disappearing-message timer: 1 week ("Disappears after 1 week", MSGR-5.3-IOS).
        public static let timerSeconds = 604_800

        /// Wednesday 7 October 2026, 14:07 in `calendar`'s time zone: when Mara's typing indicator arrived.
        public static func artboardNow(calendar: Calendar) -> Date {
            at(calendar, hour: 14, minute: 7)
        }

        /// Writes the artboard conversation into an empty database.
        public static func seed(
            conversations: ConversationStore,
            messages: MessageStore,
            calendar: Calendar
        ) throws(MsgrStorageError) {
            try conversations.insertConversation(
                NewConversation(
                    id: conversationID,
                    kind: .direct,
                    title: title,
                    recipientAci: peerAci,
                    unreadCount: 1,
                    pinned: true,
                    timerSeconds: timerSeconds
                )
            )
            for row in artboardMessages(calendar: calendar) {
                try conversations.insertMessage(row)
            }
            try messages.apply(
                .typing(started: true),
                guid: "fixture-typing",
                sourceAci: peerAci,
                sourceDeviceId: 1,
                receivedAt: milliseconds(artboardNow(calendar: calendar))
            )
        }

        /// MSGR-5.7-IOS: the artboard conversation plus `laterID`, four pins in order (question, reply, call me,
        /// later),
        /// so the fourth released the oldest and the banner reads "Pinned: Free at 6. Calling then." and "1 of 3", a
        /// ❤️ from Mara and this account's own 👍 on the reply, and the reply edited to `editedReplyText` (its status
        /// reads
        /// "Edited · 14:02 · Read").
        public static func seedPinned(
            conversations: ConversationStore,
            messages: MessageStore,
            calendar: Calendar
        ) throws(MsgrStorageError) {
            try seed(conversations: conversations, messages: messages, calendar: calendar)
            try conversations.insertMessage(
                NewMessage(
                    id: laterID,
                    conversationID: conversationID,
                    timestamp: milliseconds(at(calendar, hour: 14, minute: 7)),
                    body: laterText,
                    direction: .outgoing,
                    status: .delivered
                )
            )
            let now = milliseconds(artboardNow(calendar: calendar))
            for (offset, id) in [questionID, replyID, callMeID, laterID].enumerated() {
                try messages.recordOwnPin(messageID: id, unpin: false, at: now + Int64(offset))
            }
            for (emoji, sender) in [("❤️", peerAci), ("👍", selfAci)] {
                try messages.recordOwnReaction(
                    messageID: replyID,
                    emoji: emoji,
                    remove: false,
                    localAci: sender,
                    at: now
                )
            }
            try messages.recordOwnEdit(messageID: replyID, body: editedReplyText, at: now)
        }

        /// The view-once photo's and the voice message's attachment ids (made up; never fetched).
        public static let viewOnceAttachmentID = "5a0c1d2e-3f40-4152-8637-48596a7b8c9d"
        public static let voiceAttachmentID = "6b1d2e3f-4051-4263-9748-596a7b8c9dae"

        /// Adds, after `seed`, an incoming view-once photo at 14:03 and an incoming 42-second voice message at 14:04,
        /// both already stored in the encrypted attachment store as `viewOncePhoto` / `voice` (the caller sealed them),
        /// then re-applies Mara's typing (an incoming message clears it). Returns their message ids.
        @discardableResult
        public static func seedAttachments(
            messages: MessageStore,
            calendar: Calendar,
            viewOncePhoto: AttachmentLocalFile,
            voice: AttachmentLocalFile,
            voiceMilliseconds: Int64 = 42000
        ) throws(MsgrStorageError) -> (viewOnce: String, voice: String) {
            let photoID = try storedIncoming(
                messages: messages,
                guid: "fixture-view-once",
                at: milliseconds(at(calendar, hour: 14, minute: 3)),
                file: NewAttachment(
                    remoteID: viewOnceAttachmentID,
                    contentType: "image/jpeg",
                    size: 1,
                    width: 320,
                    height: 240,
                    viewOnce: true,
                    digest: Data(count: 32),
                    transportKey: Data(count: 32),
                    transportNonce: Data(count: 12),
                    state: .pending
                ),
                stored: viewOncePhoto
            )
            let voiceID = try storedIncoming(
                messages: messages,
                guid: "fixture-voice",
                at: milliseconds(at(calendar, hour: 14, minute: 4)),
                file: NewAttachment(
                    remoteID: voiceAttachmentID,
                    contentType: "audio/mp4",
                    size: 1,
                    durationMs: voiceMilliseconds,
                    digest: Data(count: 32),
                    transportKey: Data(count: 32),
                    transportNonce: Data(count: 12),
                    state: .pending
                ),
                stored: voice
            )
            try messages.apply(
                .typing(started: true),
                guid: "fixture-typing-after-attachments",
                sourceAci: peerAci,
                sourceDeviceId: 1,
                receivedAt: milliseconds(artboardNow(calendar: calendar))
            )
            return (photoID, voiceID)
        }

        /// The ordinary photo's attachment id (made up; never fetched).
        public static let photoAttachmentID = "7c2e3f40-5162-4374-a859-6a7b8c9daebf"

        /// MSGR-5.9-IOS: adds, after `seedAttachments`, an incoming ordinary (not view-once) photo at 14:05, already
        /// stored in the encrypted attachment store as `photo` (the caller sealed it) — the thumbnail the image viewer
        /// opens — then re-applies Mara's typing. Returns its message id.
        @discardableResult
        public static func seedPhoto(
            messages: MessageStore,
            calendar: Calendar,
            photo: AttachmentLocalFile
        ) throws(MsgrStorageError) -> String {
            let photoID = try storedIncoming(
                messages: messages,
                guid: "fixture-photo",
                at: milliseconds(at(calendar, hour: 14, minute: 5)),
                file: NewAttachment(
                    remoteID: photoAttachmentID,
                    contentType: "image/jpeg",
                    size: 1,
                    width: 320,
                    height: 240,
                    digest: Data(count: 32),
                    transportKey: Data(count: 32),
                    transportNonce: Data(count: 12),
                    state: .pending
                ),
                stored: photo
            )
            try messages.apply(
                .typing(started: true),
                guid: "fixture-typing-after-photo",
                sourceAci: peerAci,
                sourceDeviceId: 1,
                receivedAt: milliseconds(artboardNow(calendar: calendar))
            )
            return photoID
        }

        private static func storedIncoming(
            messages: MessageStore,
            guid: String,
            at timestamp: Int64,
            file: NewAttachment,
            stored: AttachmentLocalFile
        ) throws(MsgrStorageError) -> String {
            let outcome = try messages.apply(
                .attachment(timestamp: timestamp, body: nil, attachments: [file]),
                guid: guid,
                sourceAci: peerAci,
                sourceDeviceId: 1,
                receivedAt: timestamp
            )
            guard case let .storedAttachment(messageID, _) = outcome else { throw .writeFailed }
            try messages.markStored(messageID: messageID, position: 0, file: stored)
            return messageID
        }

        /// The four artboard rows, oldest first.
        private static func artboardMessages(calendar: Calendar) -> [NewMessage] {
            let question = milliseconds(at(calendar, hour: 13, minute: 58))
            return [
                NewMessage(
                    id: systemID,
                    conversationID: conversationID,
                    timestamp: milliseconds(at(calendar, hour: 13, minute: 50)),
                    body: "You set disappearing messages to 1 week",
                    kind: .system,
                    direction: .outgoing
                ),
                NewMessage(
                    id: questionID,
                    conversationID: conversationID,
                    timestamp: question,
                    body: "Did the draft agreement come through?",
                    senderAci: peerAci,
                    status: .read
                ),
                NewMessage(
                    id: replyID,
                    conversationID: conversationID,
                    timestamp: milliseconds(at(calendar, hour: 14, minute: 2)),
                    body: "Yes, reading it now. Sending notes tonight.",
                    direction: .outgoing,
                    status: .read,
                    quoteTimestamp: question,
                    quoteAuthorAci: peerAci,
                    quoteText: "Did the draft agreement come through?"
                ),
                NewMessage(
                    id: callMeID,
                    conversationID: conversationID,
                    timestamp: milliseconds(at(calendar, hour: 14, minute: 6)),
                    body: "Call me when you're free",
                    senderAci: peerAci
                ),
            ]
        }

        private static func milliseconds(_ date: Date) -> Int64 {
            Int64((date.timeIntervalSince1970 * 1000).rounded())
        }

        private static func at(_ calendar: Calendar, hour: Int, minute: Int) -> Date {
            let components = DateComponents(year: 2026, month: 10, day: 7, hour: hour, minute: minute)
            guard let date = calendar.date(from: components) else {
                preconditionFailure("the artboard date is valid in every Gregorian calendar")
            }
            return date
        }
    }

    public extension ConversationFixture {
        // MARK: Links (MSGR-5.11-IOS)

        /// The incoming message with two links (`-msgr-ui-test-chats conversation-links`).
        static let linksIncomingID = "mara-okafor-1408"
        /// The outgoing message with two links.
        static let linksOutgoingID = "mara-okafor-1409"
        /// The incoming message whose text only looks like links (a `javascript:` URL and a bare host).
        static let linksDecoyID = "mara-okafor-1410"
        /// The links the incoming message's body holds, in order: a query and fragment followed by a full stop, and an
        /// internationalized host in parentheses. Each sits on its own short line (the second and fourth of four), so
        /// none wraps inside the bubble and a UI test can find each by its line.
        static let incomingLinkTexts = [
            "https://a.example/p?q=1#top",
            "https://münchen.example/w#k",
        ]
        /// The links the outgoing message's body holds, in order: a query and fragment followed by `!`, and an http
        /// link followed by a comma.
        static let outgoingLinkTexts = [
            "https://t.example/o?id=7#s",
            "http://ex.net/a/b",
        ]
        static let linksIncomingText = "Agenda:\n\(incomingLinkTexts[0]).\nMap\n(\(incomingLinkTexts[1]))"
        static let linksOutgoingText =
            "Tickets:\n\(outgoingLinkTexts[0])!\nAlso\n\(outgoingLinkTexts[1]), thanks"
        static let linksDecoyText = "Not links: javascript:alert(1) and www.plain.example"

        /// MSGR-5.11-IOS: the artboard conversation (`seed`) plus, after it, the incoming `linksIncomingText` at 14:08,
        /// the outgoing `linksOutgoingText` at 14:09 (read) and the incoming `linksDecoyText` at 14:10.
        static func seedLinks(
            conversations: ConversationStore,
            messages: MessageStore,
            calendar: Calendar
        ) throws(MsgrStorageError) {
            try seed(conversations: conversations, messages: messages, calendar: calendar)
            for message in [
                NewMessage(
                    id: linksIncomingID,
                    conversationID: conversationID,
                    timestamp: milliseconds(at(calendar, hour: 14, minute: 8)),
                    body: linksIncomingText,
                    senderAci: peerAci
                ),
                NewMessage(
                    id: linksOutgoingID,
                    conversationID: conversationID,
                    timestamp: milliseconds(at(calendar, hour: 14, minute: 9)),
                    body: linksOutgoingText,
                    direction: .outgoing,
                    status: .read
                ),
                NewMessage(
                    id: linksDecoyID,
                    conversationID: conversationID,
                    timestamp: milliseconds(at(calendar, hour: 14, minute: 10)),
                    body: linksDecoyText,
                    senderAci: peerAci
                ),
            ] {
                try conversations.insertMessage(message)
            }
        }
    }
#endif
