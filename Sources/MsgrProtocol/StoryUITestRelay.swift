#if DEBUG
    import Foundation
    import LibSignalClient
    import MsgrAPI
    import MsgrCore
    import MsgrSecurity
    import MsgrStorage

    /// Genuine encrypted ingress over an isolated peer. Only the relay transport is substituted.
    public enum StoryUITestRelay {
        public static func deliver(
            database: MsgrDatabase, keychain: any KeychainStoring, localAci: String, authorAci: String, now: Int64
        ) async throws -> Bool {
            let localHTTP = PreviewUITestHTTP()
            let localClient = localHTTP.client(aci: localAci)
            let localStore = MsgrSignalProtocolStore(database: database, keychain: keychain)
            try await PreKeyManager(store: localStore, client: localClient).generateInitialBatch()
            let upload = try localHTTP.upload()
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let keys = InMemoryKeychain()
            try InAppBannerUITestRelay.installIdentity(in: keys)
            let peer = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: keys
            )
            let peerHTTP = PreviewUITestHTTP()
            try peerHTTP.setBundle(MsgrAPI.PreKeyBundle(identityKey: upload.identityKey, devices: [
                MsgrAPI.PreKeyBundle.Device(
                    deviceId: 1, registrationId: Int(localStore.localRegistrationId(context: NullContext())),
                    signedPreKey: upload.signedPreKey, preKey: upload.oneTimePreKeys[0],
                    pqPreKey: upload.pqOneTimePreKeys[0]
                ),
            ]))
            let peerSender = MessageSender(
                store: MsgrSignalProtocolStore(database: peer, keychain: keys), messages: MessageStore(database: peer),
                client: peerHTTP.client(aci: authorAci)
            )
            guard let story = ContentDocument.Story(timestamp: now, text: .init(
                body: "encrypted ingress", background: StoryRules.defaultBackground, font: "display"
            )) else { throw URLError(.cannotDecodeContentData) }
            try await peerSender.submit(.story(story), timestamp: now, to: localAci)
            let batch = try peerHTTP.batch(to: localAci)
            guard let message = batch.messages.first else { throw URLError(.cannotDecodeContentData) }
            let guid = UUID().uuidString.lowercased()
            let messages = MessageStore(database: database)
            let processor = EnvelopeProcessor(
                store: localStore, messages: messages,
                sender: MessageSender(store: localStore, messages: messages, client: localClient),
                localAci: localAci, localDeviceId: 1,
                clock: PreKeyClock { Date(timeIntervalSince1970: Double(now) / 1000) }
            )
            let coordinator = DeliveryCoordinator(processor: processor, messages: messages, client: localClient)
            let decision = await coordinator.handle(IncomingEnvelope(
                guid: guid, type: "story", sourceAci: authorAci, sourceDeviceId: 1,
                timestamp: now, content: message.content
            ))
            return try decision == .ack && messages.isProcessed(guid: guid)
        }
    }
#endif
