#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrProtocol
    import MsgrStorage

    /// MSGR-4.29-IOS: the `-msgr-ui-test-scroll images` history's photos. Opening the conversation lays each one out
    /// as its small placeholder first; the screen then decrypts it from the encrypted attachment store and swaps in
    /// the scaled photo, so the rows grow AFTER the open's follow has scrolled — the asynchronous sizing the open must
    /// still land at the bottom through. Never built in Release.
    extension UITestConversationMessaging {
        /// The history rows each photo is stored right after: among the newest rows, so they are laid out on open,
        /// with the text row `scroll-history-83` still the newest message.
        static let scrollImageAfter = [78, 80, 82]

        /// Stores one incoming photo after each of `scrollImageAfter`'s rows (the history written with timestamps
        /// `start + 2 * index`), each already sealed into `attachmentStore` and marked stored, as a finished download
        /// leaves it. Returns the photos' message ids, oldest first.
        @discardableResult
        static func seedScrollImages(
            messages: MessageStore,
            attachmentStore: EncryptedAttachmentStore?,
            start: Int64
        ) throws(MsgrStorageError) -> [String] {
            var ids: [String] = []
            for index in scrollImageAfter {
                guard let attachmentStore,
                      let file = try? attachmentStore.storeOutgoing(plaintext: UITestFixtureMedia.photo())
                else { throw .writeFailed }
                let timestamp = start + Int64(index) * 2 + 1
                let outcome = try messages.apply(
                    .attachment(timestamp: timestamp, body: nil, attachments: [NewAttachment(
                        remoteID: UUID().uuidString.lowercased(),
                        contentType: "image/jpeg",
                        size: 1,
                        width: 320,
                        height: 240,
                        digest: Data(count: 32),
                        transportKey: Data(count: 32),
                        transportNonce: Data(count: 12),
                        state: .pending
                    )]),
                    guid: "fixture-scroll-image-\(index)",
                    sourceAci: ConversationFixture.peerAci,
                    sourceDeviceId: 1,
                    receivedAt: timestamp
                )
                guard case let .storedAttachment(messageID, _) = outcome else { throw .writeFailed }
                try messages.markStored(messageID: messageID, position: 0, file: file)
                ids.append(messageID)
            }
            return ids
        }
    }
#endif
