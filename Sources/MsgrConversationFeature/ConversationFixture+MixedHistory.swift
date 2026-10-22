#if DEBUG
    import Foundation
    import MsgrStorage

    /// DEBUG builds only (MSGR-4.13-IOS): a deterministic long, MIXED-content history after the Conversation artboard,
    /// for the relayout regressions (`-msgr-ui-test-scroll mixed`) and their XCTests. Compiled out of Release.
    ///
    /// `mixedHistoryCount` rows, oldest first, cycle through seven shapes so every row type the list draws is
    /// realized, recycled and re-measured while scrolling: a one-line incoming text, a three-line outgoing text, an
    /// incoming reply quoting the row before it, a system line, a long wrapping incoming paragraph, an incoming image
    /// placeholder (a `pending` attachment with a caption, never downloaded) and a one-line outgoing text. Every body
    /// (and every system line) starts "Mixed history <n>", so a screen reader of the list can name the row whatever id
    /// storage gave it. Every row is a normal message: no disappearing-message expiry (`expiresAt` nil, no sender
    /// timer) and no view-once file. The newest outgoing row is left pending (no status), so a test can move its
    /// status forward; every other row is read.
    public extension ConversationFixture {
        /// How many mixed rows `seedMixedHistory` writes (MSGR-4.13-IOS asks for at least 80).
        static let mixedHistoryCount = 84
        /// How many distinct row shapes the history cycles through.
        static let mixedShapeCount = 7

        /// The id of mixed row `index` written by `insertMessage` (every shape but the attachment placeholder, whose
        /// id `MessageStore.apply` assigns: see `MixedHistory.ids`).
        static func mixedHistoryID(_ index: Int) -> String {
            "mixed-history-\(index)"
        }

        /// The first line of mixed row `index`'s body (or system line).
        static func mixedHistoryLabel(_ index: Int) -> String {
            "Mixed history \(index)"
        }

        /// What `seedMixedHistory` wrote: every row id oldest first, the pending attachment placeholders' ids, and the
        /// pending outgoing row whose status a test can move.
        struct MixedHistory: Equatable, Sendable {
            public let ids: [String]
            public let attachmentIDs: [String]
            public let pendingOutgoingID: String
        }

        /// The shape of mixed row `index`.
        enum MixedShape: Int, CaseIterable, Sendable {
            case incomingLine
            case outgoingMultiline
            case quotedReply
            case system
            case longParagraph
            case attachmentPlaceholder
            case outgoingLine

            public init(index: Int) {
                self = MixedShape(rawValue: index % ConversationFixture.mixedShapeCount) ?? .incomingLine
            }
        }

        /// Writes the mixed history into a database already seeded with `seed` (the Mara Okafor conversation), its
        /// rows one second apart starting a minute after `artboardNow`, so they sort after the artboard's four.
        @discardableResult
        static func seedMixedHistory(
            conversations: ConversationStore,
            messages: MessageStore,
            calendar: Calendar,
            count: Int = mixedHistoryCount
        ) throws(MsgrStorageError) -> MixedHistory {
            let start = Int64((artboardNow(calendar: calendar).timeIntervalSince1970 * 1000).rounded()) + 60000
            let lastOutgoing = (0 ..< count).last { MixedShape(index: $0) == .outgoingLine }
            var ids: [String] = []
            var attachmentIDs: [String] = []
            for index in 0 ..< count {
                let timestamp = start + Int64(index) * 1000
                let shape = MixedShape(index: index)
                if shape == .attachmentPlaceholder {
                    let id = try placeholder(index: index, timestamp: timestamp, messages: messages)
                    ids.append(id)
                    attachmentIDs.append(id)
                    continue
                }
                try conversations.insertMessage(
                    mixedMessage(index: index, shape: shape, timestamp: timestamp, pending: index == lastOutgoing)
                )
                ids.append(mixedHistoryID(index))
            }
            return MixedHistory(
                ids: ids,
                attachmentIDs: attachmentIDs,
                pendingOutgoingID: lastOutgoing.map(mixedHistoryID) ?? ""
            )
        }

        /// The body of mixed row `index` (a system row's line; an attachment placeholder's caption), always starting
        /// with `mixedHistoryLabel(index)`.
        static func mixedHistoryBody(_ index: Int) -> String {
            let label = mixedHistoryLabel(index)
            switch MixedShape(index: index) {
            case .incomingLine, .outgoingLine:
                return label
            case .outgoingMultiline:
                return "\(label)\nsecond line of the outgoing note\nthird line, after a break"
            case .quotedReply:
                return "\(label): replying to the message above"
            case .system:
                return "\(label) · Safety tip: verify new devices"
            case .longParagraph:
                return "\(label) — " + String(
                    repeating: "a long paragraph that wraps across several lines of the bubble ",
                    count: 3
                )
            case .attachmentPlaceholder:
                return "\(label) · photo"
            }
        }

        private static func mixedMessage(
            index: Int,
            shape: MixedShape,
            timestamp: Int64,
            pending: Bool
        ) -> NewMessage {
            // An incoming, read text unless the shape says otherwise.
            var message = NewMessage(
                id: mixedHistoryID(index),
                conversationID: conversationID,
                timestamp: timestamp,
                body: mixedHistoryBody(index),
                senderAci: peerAci,
                status: .read
            )
            switch shape {
            case .outgoingMultiline, .outgoingLine:
                message.senderAci = nil
                message.direction = .outgoing
                message.status = pending ? nil : .read
            case .quotedReply:
                // Quotes the outgoing row before it (no author aci: resolved to "You" in storage).
                message.quoteTimestamp = timestamp - 1000
                message.quoteText = mixedHistoryBody(index - 1)
            case .system:
                message.senderAci = nil
                message.kind = .system
                message.direction = .outgoing
                message.status = nil
            case .incomingLine, .longParagraph, .attachmentPlaceholder:
                break
            }
            return message
        }

        /// An incoming image message whose file is still `pending` (never fetched: a made-up remote id and zero keys),
        /// captioned with its label, applied like a received envelope.
        private static func placeholder(
            index: Int,
            timestamp: Int64,
            messages: MessageStore
        ) throws(MsgrStorageError) -> String {
            let remoteID = String(format: "7c2e3f40-5162-4374-8a85-%012ld", index)
            let outcome = try messages.apply(
                .attachment(
                    timestamp: timestamp,
                    body: mixedHistoryBody(index),
                    attachments: [
                        NewAttachment(
                            remoteID: remoteID,
                            contentType: "image/jpeg",
                            size: 1,
                            width: 320,
                            height: 480,
                            digest: Data(count: 32),
                            transportKey: Data(count: 32),
                            transportNonce: Data(count: 12),
                            state: .pending
                        ),
                    ]
                ),
                guid: "fixture-mixed-attachment-\(index)",
                sourceAci: peerAci,
                sourceDeviceId: 1,
                receivedAt: timestamp
            )
            guard case let .storedAttachment(messageID, _) = outcome else { throw .writeFailed }
            return messageID
        }
    }
#endif
