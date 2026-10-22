#if DEBUG
    import Foundation
    import LibSignalClient
    import MsgrAPI
    import MsgrSecurity
    import MsgrStorage

    /// Two real Signal identities for the composer UI proof. Only the HTTP relay is substituted.
    /// The receiving database is the one the conversation observes and reopens after restart.
    /// Optional thumbnails are covered separately by the encrypted attachment integration tests.
    public actor EncryptedPreviewUITestRelay {
        private struct Channel: Sendable {
            let sender: MessageSender
            let processor: EnvelopeProcessor
            let http: PreviewUITestHTTP
            let conversation: String
            let peerAci: String
            let localAci: String
        }

        private var channel: Channel?
        private var directory: URL?

        public init() {}

        deinit {
            if let directory {
                try? FileManager.default.removeItem(at: directory)
            }
        }

        public func send(
            body: String, preview: OutgoingLinkPreview?, receiver: MsgrDatabase, peerAci: String, localAci: String
        ) async throws {
            let connection: Channel
            if let channel {
                connection = channel
            } else {
                connection = try await makeChannel(receiver: receiver, peerAci: peerAci, localAci: localAci)
                channel = connection
            }
            _ = try await connection.sender.sendText(
                conversationID: connection.conversation, body: body, linkPreview: preview
            )
            let batch = try connection.http.batch(to: localAci)
            let message = try require(batch.messages.first { $0.destinationDeviceId == 1 })
            // The captured relay request must contain ciphertext, never the body or card metadata.
            let wire = try MsgrWire.makeEncoder().encode(batch)
            let plaintexts = [body, preview?.url, preview?.title, preview?.description].compactMap(\.self)
            for text in plaintexts where !text.isEmpty {
                guard wire.range(of: Data(text.utf8)) == nil else { throw URLError(.cannotDecodeContentData) }
            }
            _ = try await connection.processor.process(IncomingEnvelope(
                guid: UUID().uuidString.lowercased(), type: message.type,
                sourceAci: connection.peerAci, sourceDeviceId: 1,
                timestamp: batch.timestamp, content: message.content
            ))
        }

        private func makeChannel(receiver: MsgrDatabase, peerAci: String, localAci: String) async throws -> Channel {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString,
                isDirectory: true
            )
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            directory = root
            let localKeys = Self.keys()
            let peerKeys = Self.keys()
            let senderDB = try MsgrDatabase.open(
                at: root.appendingPathComponent(MsgrDatabase.fileName),
                keychain: peerKeys
            )
            let localStore = MsgrSignalProtocolStore(database: receiver, keychain: localKeys)
            let peerStore = MsgrSignalProtocolStore(database: senderDB, keychain: peerKeys)
            let http = PreviewUITestHTTP()
            let localClient = http.client(aci: localAci)
            let peerClient = http.client(aci: peerAci)
            try await PreKeyManager(store: localStore, client: localClient).generateInitialBatch()
            let upload = try http.upload()
            let device = try MsgrAPI.PreKeyBundle.Device(
                deviceId: 1, registrationId: Int(localStore.localRegistrationId(context: NullContext())),
                signedPreKey: upload.signedPreKey, preKey: upload.oneTimePreKeys[0],
                pqPreKey: upload.pqOneTimePreKeys[0]
            )
            try http.setBundle(MsgrAPI.PreKeyBundle(identityKey: upload.identityKey, devices: [device]))
            let messages = MessageStore(database: receiver)
            let sender = MessageSender(store: peerStore, messages: MessageStore(database: senderDB), client: peerClient)
            let receiptSender = MessageSender(store: localStore, messages: messages, client: localClient)
            let conversation = try ConversationStore(database: senderDB).openOrCreateDirectConversation(aci: localAci)
            return Channel(
                sender: sender,
                processor: EnvelopeProcessor(
                    store: localStore, messages: messages, sender: receiptSender, localAci: localAci, localDeviceId: 1
                ),
                http: http, conversation: conversation, peerAci: peerAci, localAci: localAci
            )
        }

        private static func keys() -> InMemoryKeychain {
            InMemoryKeychain(seed: [
                KeychainItem.identityKeyPair.rawValue: IdentityKeyPair.generate().serialize(),
                KeychainItem.registrationId.rawValue: Data(String(UInt32.random(in: 1 ... 16380)).utf8),
            ])
        }

        private func require<T>(_ value: T?) throws -> T {
            guard let value else { throw URLError(.cannotDecodeContentData) }
            return value
        }
    }
#endif
