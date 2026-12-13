#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrProtocol
    import MsgrSecurity
    import MsgrStorage

    /// DEBUG builds only (MSGR-18.2-IOS): `-msgr-ui-test-contact-profile [known|photo|unknown]` with
    /// `-msgr-ui-test-chats conversation` drives the contact profile against the store, never a server:
    /// - Mara gets one stored identity key (trusted on first use), so Mark as verified flips the REAL verified flag
    ///   the snapshot reads (`UITestStoreSafetyNumbers`);
    /// - `known` (the default) also records her decrypted profile name `profileName` and username `username`;
    ///   `photo` also seeds a JPEG, and `unknown` records neither name nor username;
    /// - the conversation's messaging is the storage-backed `UITestConversationMessaging` (the fake relay): Block /
    ///   Unblock, the timer and Mute notifications write what the live path stores.
    extension UITestLaunchMode {
        static let contactProfileArgument = "-msgr-ui-test-contact-profile"
        /// The fixture's decrypted profile name and username.
        static let contactProfileName = "Mara Okafor"
        static let contactProfileUsername = "mara.42"

        enum ContactProfileFixture: String {
            case known
            case photo
            case unknown
        }

        /// The fixture the launch asks for: nil without the argument, `known` when it is last or followed by another
        /// argument.
        static func contactProfileFixture(
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> ContactProfileFixture? {
            guard isActive(arguments: arguments), let index = arguments.firstIndex(of: contactProfileArgument) else {
                return nil
            }
            guard arguments.indices.contains(index + 1) else { return .known }
            return ContactProfileFixture(rawValue: arguments[index + 1]) ?? .known
        }

        /// A UI-test conversation's messaging and safety numbers: the storage-backed `UITestConversationMessaging` for
        /// the scroll / link-preview launches, the call fixture, the contact-profile launch and MSGR-29.2-IOS's
        /// chat-background pick launch and MSGR-32.3-IOS's hardware-keyboard launch (so a Return-send is observable;
        /// Noop otherwise, which never reaches a server); the store-backed verified flag
        /// for the contact-profile launch, the pinned fixture otherwise.
        static func conversationSeams(
            database: LaunchDatabase,
            attachmentStore: EncryptedAttachmentStore
        ) -> (any ConversationMessaging, any SafetyNumberVerifying) {
            let profile = contactProfileFixture() != nil
            let local = UITestConversationMessaging.isActive || UITestCallFixture.isRequested || profile ||
                UITestInAppBanner.isRequested || chatBackgroundStoreRequested() || storeMuteRequested() ||
                UITestHardwareKeyboard.isRequested
            let messaging: any ConversationMessaging = local
                ? UITestConversationMessaging(database: database, attachmentStore: attachmentStore)
                : NoopConversationMessaging()
            let safetyNumbers: any SafetyNumberVerifying = profile
                ? UITestStoreSafetyNumbers(database: database)
                : FixtureSafetyNumbers()
            return (messaging, safetyNumbers)
        }

        /// Seeds Mara's identity and optional profile after the conversation seed.
        static func seedContactProfile(into database: MsgrDatabase, arguments: [String]) throws(MsgrStorageError) {
            guard let fixture = contactProfileFixture(arguments: arguments) else { return }
            do {
                try ContactProfileUITestIdentity.seedPeerIdentity(aci: ConversationFixture.peerAci, database: database)
            } catch {
                throw .writeFailed
            }
            guard fixture != .unknown else { return }
            let peers = PeerProfileStore(database: database)
            let key = Data(repeating: 0x7A, count: PeerProfileStore.keyLength)
            try peers.learnProfileKey(aci: ConversationFixture.peerAci, key: key)
            try peers.recordFetch(
                aci: ConversationFixture.peerAci,
                key: key,
                profile: FetchedProfile(
                    name: ProfileName(contactProfileName),
                    about: nil,
                    avatar: fixture == .photo ? UITestFixtureMedia.photo() : nil
                ),
                now: 0
            )
            guard let username = Username(contactProfileUsername) else { throw .corruptRecord }
            try peers.rememberUsername(aci: ConversationFixture.peerAci, username: username)
        }
    }

    /// The contact-profile launch's safety numbers: the fixture's pinned digits and QR (no identity is computed — the
    /// UI-test keychain holds no identity key), but the verified flag is the STORE's: `setVerified` writes it through
    /// `SafetyNumberStore`, and `isVerified` reads the conversation snapshot, exactly what the header and the profile
    /// draw. Nothing leaves the device.
    actor UITestStoreSafetyNumbers: SafetyNumberVerifying {
        private let database: LaunchDatabase
        private let fixture = FixtureSafetyNumbers()

        init(database: LaunchDatabase) {
            self.database = database
        }

        func safetyNumber(conversationID: String) async throws -> SafetyNumber {
            let pinned = try await fixture.safetyNumber(conversationID: conversationID)
            let verified = try MessageStore(database: database.database()).snapshot(conversationID: conversationID)
                .isVerified
            return SafetyNumber(digits: pinned.digits, scannable: pinned.scannable, isVerified: verified)
        }

        func compare(scanned: Data, conversationID: String) async throws -> SafetyNumberComparison {
            try await fixture.compare(scanned: scanned, conversationID: conversationID)
        }

        func setVerified(_ verified: Bool, conversationID: String) async throws {
            try SafetyNumberStore(database: database.database(), keychain: InMemoryKeychain())
                .setVerified(verified, conversationID: conversationID)
        }

        func acceptSafetyNumberChange(conversationID: String) async throws {
            try SafetyNumberStore(database: database.database(), keychain: InMemoryKeychain())
                .acceptIdentityChange(conversationID: conversationID)
        }
    }
#endif
