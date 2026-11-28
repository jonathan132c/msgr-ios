#if DEBUG
    import Foundation
    import LibSignalClient
    import MsgrAPI
    import MsgrSecurity
    import MsgrStorage

    /// Encrypted in-process relay for the foreground banner proofs. Uses the launch's actual receiver DB/keychain,
    /// real Signal sessions and real DeliveryCoordinator callbacks. Only transport is substituted; no direct insert
    /// of a received text and no call to the shell's delivery callback. Prepared sessions precede timed ingress.
    public actor InAppBannerUITestRelay {
        public static let mara = "8b0f5a7e-3c2d-4e61-9f8a-1d2c3b4a5e6f"
        public static let dad = "00000000-0000-4000-8000-000000000002"
        public static let groupID = "00000000-0000-4000-8000-000000000003"

        /// The shell gives these parts directly to its normal DeliveryModel.
        public struct Receiver: Sendable {
            public let client: MsgrClient
            public let coordinator: DeliveryCoordinator
            public let messages: MessageStore
            public let relay: InAppBannerUITestRelay
        }

        private struct Peer: Sendable {
            let sender: MessageSender
            let http: PreviewUITestHTTP
            let conversation: String
            let groups: GroupStore
            let groupConversation: String
        }

        private let receiver: MsgrDatabase
        private let localStore: MsgrSignalProtocolStore
        private let http: PreviewUITestHTTP
        private let localAci: String
        private let coordinator: DeliveryCoordinator
        private var peers: [String: Peer] = [:]
        /// Each peer's last delivered text timestamp (what an `own` reaction names).
        private var lastText: [String: Int64] = [:]
        private var directories: [URL] = []
        /// The preparation step running or last failed; names a failure in the UI proof's message.
        public private(set) var step = "idle"

        /// `step` plus every route the receiver's and the peers' fake relays answered.
        public var diagnostics: String {
            let peerRoutes = peers.map { "\($0.key.prefix(4)):\($0.value.http.servedRoutes)" }
            return "\(step) receiver=\(http.servedRoutes) peers=\(peerRoutes)"
        }

        /// Seeds genuine serialized identities only for this opt-in DEBUG launch, before the store is opened.
        public nonisolated static func installIdentity(in keychain: any KeychainStoring) throws {
            try keychain.set(IdentityKeyPair.generate().serialize(), for: .identityKeyPair)
            try keychain.set(Data("4711".utf8), for: .registrationId)
        }

        public nonisolated static func makeReceiver(
            database: MsgrDatabase, keychain: any KeychainStoring, localAci: String,
            onNewText: @escaping @Sendable (String) async -> Void,
            onReaction: @escaping @Sendable (ReactionNotice) async -> Void = { _ in }
        ) -> Receiver {
            let http = PreviewUITestHTTP()
            let client = http.client(aci: localAci)
            let store = MsgrSignalProtocolStore(database: database, keychain: keychain)
            let messages = MessageStore(database: database)
            let sender = MessageSender(store: store, messages: messages, client: client)
            let processor = EnvelopeProcessor(
                store: store, messages: messages, sender: sender, localAci: localAci, localDeviceId: 1
            )
            let coordinator = DeliveryCoordinator(
                processor: processor, messages: messages, client: client, onNewText: onNewText,
                onReaction: onReaction
            )
            return Receiver(
                client: client, coordinator: coordinator, messages: messages,
                relay: Self(
                    receiver: database, localStore: store, http: http, localAci: localAci, coordinator: coordinator
                )
            )
        }

        private init(
            receiver: MsgrDatabase, localStore: MsgrSignalProtocolStore, http: PreviewUITestHTTP,
            localAci: String, coordinator: DeliveryCoordinator
        ) {
            self.receiver = receiver
            self.localStore = localStore
            self.http = http
            self.localAci = localAci
            self.coordinator = coordinator
        }

        deinit {
            for directory in directories {
                try? FileManager.default.removeItem(at: directory)
            }
        }

        /// Completion is the readiness signal: both peer sessions and a real group sender-key chain are installed.
        public func prepare() async throws {
            guard peers.isEmpty else { return }
            step = "prekeys"
            try await PreKeyManager(store: localStore, client: http.client(aci: localAci)).generateInitialBatch()
            step = "upload"
            let upload = try http.upload()
            let record = GroupRecord(
                id: Self.groupID, key: Data(repeating: 0x31, count: 32), revision: 1, name: "Tenants Union",
                members: [
                    GroupMember(aci: localAci, role: .member, displayName: "Rowan"),
                    GroupMember(aci: Self.mara, role: .admin, displayName: "Mara Okafor"),
                ]
            )
            _ = try GroupStore(database: receiver).save(record, conversationID: "banner-group")
            for (index, aci) in [Self.mara, Self.dad].enumerated() {
                step = "peer \(index)"
                let peer = try makePeer(aci: aci, index: index, upload: upload, group: record)
                peers[aci] = peer
                // Warm a real 1:1 session without storing a text or requesting a notification.
                step = "warm submit \(index)"
                try await peer.sender.submit(.typing(.stopped, timestamp: 1), timestamp: 1, to: localAci)
                step = "warm deliver \(index)"
                try await deliverDirect(peer, source: aci)
            }
            step = "sender key"
            guard let mara = peers[Self.mara] else { throw URLError(.cannotDecodeContentData) }
            try await mara.sender.submit(
                .senderKeyDistribution(
                    groupId: Self.groupID,
                    distributionMessage: distribution(mara)
                ), timestamp: 2, to: localAci
            )
            try await deliverDirect(mara, source: Self.mara)
            try mara.groups.setSenderKeyDistributed(groupID: Self.groupID, true)
            step = "ready"
        }

        /// Returns only after commit AND the real coordinator's notification callback have completed.
        public func send(from aci: String, body: String, group: Bool = false, corrupt: Bool = false) async throws {
            guard let peer = peers[aci] else { throw URLError(.cannotConnectToHost) }
            if group {
                try await peer.sender.sendGroupText(
                    conversationID: peer.groupConversation, body: body, groups: peer.groups
                )
                let batch = try peer.http.groupBatch()
                guard let message = batch.messages.first(where: { $0.destinationAci == localAci }) else {
                    throw URLError(.cannotDecodeContentData)
                }
                try await deliver(IncomingEnvelope(
                    guid: UUID().uuidString.lowercased(), type: message.type, sourceAci: aci, sourceDeviceId: 1,
                    timestamp: batch.timestamp, content: message.content, groupId: Self.groupID
                ))
            } else {
                _ = try await peer.sender.sendText(conversationID: peer.conversation, body: body)
                lastText[aci] = try await deliverDirect(peer, source: aci, corrupt: corrupt)
            }
        }

        /// MSGR-19.5-IOS: what the peer reacts to — this account's own text, photo or file (stored here as an outgoing
        /// row of the receiver's conversation with the peer, as a send would leave it), or `own`: the peer's last text.
        public enum ReactionTarget: String, Sendable {
            case comment, photo, file, own
        }

        /// The peer reacts (❤️) through a real encrypted `reaction` envelope; returns only after commit AND the real
        /// coordinator's `onReaction` callback (when one is owed) completed.
        public func react(from aci: String, to target: ReactionTarget) async throws {
            guard let peer = peers[aci] else { throw URLError(.cannotConnectToHost) }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let named: ContentDocument.Target
            if target == .own {
                guard let timestamp = lastText[aci] else { throw URLError(.cannotDecodeContentData) }
                named = ContentDocument.Target(timestamp: timestamp, authorAci: aci)
            } else {
                try storeOutgoing(target, to: aci, timestamp: now)
                named = ContentDocument.Target(timestamp: now, authorAci: localAci)
            }
            let reactedAt = now + 1
            try await peer.sender.submit(
                .reaction(timestamp: reactedAt, target: named, emoji: "❤️", remove: false),
                timestamp: reactedAt, to: localAci
            )
            try await deliverDirect(peer, source: aci)
        }

        private func storeOutgoing(_ target: ReactionTarget, to aci: String, timestamp: Int64) throws {
            let conversation = try ConversationStore(database: receiver).openOrCreateDirectConversation(aci: aci)
            let messages = MessageStore(database: receiver)
            let contentType = target == .photo ? "image/jpeg" : "application/pdf"
            guard target != .comment else {
                try messages.insertOutgoing(
                    conversationID: conversation, body: "See you at 4", quote: nil, timestamp: timestamp
                )
                return
            }
            try messages.insertOutgoingAttachment(
                conversationID: conversation, body: nil,
                attachments: [NewAttachment(
                    remoteID: nil, contentType: contentType, fileName: target == .file ? "notes.pdf" : nil, size: 1,
                    digest: Data(repeating: 0, count: 32), state: .failed
                )],
                timestamp: timestamp
            )
        }

        private func makePeer(aci: String, index: Int, upload: PreKeyUpload, group: GroupRecord) throws -> Peer {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            directories.append(directory)
            let keys = InMemoryKeychain()
            try Self.installIdentity(in: keys)
            let database = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: keys
            )
            let peerHTTP = PreviewUITestHTTP()
            try peerHTTP.setBundle(MsgrAPI.PreKeyBundle(identityKey: upload.identityKey, devices: [
                MsgrAPI.PreKeyBundle.Device(
                    deviceId: 1, registrationId: Int(localStore.localRegistrationId(context: NullContext())),
                    signedPreKey: upload.signedPreKey, preKey: upload.oneTimePreKeys[index],
                    pqPreKey: upload.pqOneTimePreKeys[index]
                ),
            ]))
            let groups = GroupStore(database: database)
            let groupConversation = try groups.save(group)
            return try Peer(
                sender: MessageSender(
                    store: MsgrSignalProtocolStore(database: database, keychain: keys),
                    messages: MessageStore(database: database), client: peerHTTP.client(aci: aci)
                ),
                http: peerHTTP,
                conversation: ConversationStore(database: database).openOrCreateDirectConversation(aci: localAci),
                groups: groups, groupConversation: groupConversation
            )
        }

        private func distribution(_ peer: Peer) throws -> Data {
            let address = try ProtocolAddress(name: Self.mara, deviceId: 1)
            guard let id = UUID(uuidString: Self.groupID) else { throw URLError(.cannotDecodeContentData) }
            return try peer.sender.store.withTransaction { context in
                try Data(SenderKeyDistributionMessage(
                    from: address, distributionId: id, store: peer.sender.store, context: context
                ).serialize())
            }
        }

        /// Delivers the peer's last batch; returns its timestamp (a text's content timestamp too).
        @discardableResult
        private func deliverDirect(_ peer: Peer, source: String, corrupt: Bool = false) async throws -> Int64 {
            let batch = try peer.http.batch(to: localAci)
            guard let message = batch.messages.first else { throw URLError(.cannotDecodeContentData) }
            try await deliver(IncomingEnvelope(
                guid: UUID().uuidString.lowercased(), type: message.type, sourceAci: source, sourceDeviceId: 1,
                timestamp: batch.timestamp, content: corrupt ? Data([0, 1, 2]) : message.content
            ))
            return batch.timestamp
        }

        private func deliver(_ envelope: IncomingEnvelope) async throws {
            guard await coordinator.handle(envelope) == .ack else { throw URLError(.cannotDecodeContentData) }
        }
    }
#endif
