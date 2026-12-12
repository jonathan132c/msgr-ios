#if DEBUG
    import Foundation
    import MsgrAPI
    import MsgrChatsFeature
    import MsgrConversationFeature
    import MsgrCore
    import MsgrProtocol
    import MsgrRegistration
    import MsgrSecurity
    import MsgrSettingsFeature
    import MsgrStorage
    import MsgrStoriesFeature

    /// DEBUG builds only: lets a UI test pick the app's keychain with a launch argument, so it can show registration
    /// (`-msgr-ui-test-keychain empty`) or the tab shell (`-msgr-ui-test-keychain registered`) without a server and
    /// without touching the simulator's real Keychain, and seed the chat list (`-msgr-ui-test-chats artboard`,
    /// `artboard-no-request`, `conversation`, `conversation-pinned`, `conversation-attachments`, `conversation-links`,
    /// `conversation-avatar` (MSGR-2.15-IOS), `group`, `folders` (MSGR-4.18-IOS), `split` (MSGR-32.12-IOS) or `empty`)
    /// in a throwaway database (and, for attachments, a throwaway encrypted attachment store); `-msgr-ui-test-scroll`
    /// adds the scrolling regressions' 84 mixed-height history messages (`UITestConversationMessaging`), and
    /// `-msgr-ui-test-scroll mixed` the relayout regressions' 84 mixed-content rows instead (MSGR-4.13-IOS,
    /// `ConversationFixture.seedMixedHistory`), `-msgr-ui-test-scroll images` the plain history with stored photos
    /// among its newest rows (MSGR-4.29-IOS); `-msgr-ui-test-reduce-motion` draws the typing row as Reduce Motion
    /// would (MSGR-4.17-IOS). The whole file is compiled out of Release, so no
    /// launch argument can bypass `MsgrKeychain` or the real database in a shipped build.
    enum UITestLaunchMode {
        static let argument = "-msgr-ui-test-keychain"
        static let chatsArgument = "-msgr-ui-test-chats"
        /// `-msgr-ui-test-app-lock locked`: the launch starts behind the app lock (MSGR-4.8-IOS).
        static let appLockArgument = "-msgr-ui-test-app-lock"

        /// Whether the launch asks to start locked (`locked`, or `relock`).
        static func forcesAppLock(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            ["locked", "relock"].contains(appLockValue(arguments: arguments))
        }

        /// `-msgr-ui-test-app-lock relock` (MSGR-5.9-IOS): starts locked like `locked`, and EVERY trip to the
        /// background then counts as longer than `AppLockController.grace`, so returning to the app locks it again
        /// without the test waiting 30 s. Lets a UI test drive the real lock path over an open screen.
        static func relocksOnEveryBackground(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            appLockValue(arguments: arguments) == "relock"
        }

        /// `-msgr-ui-test-folder-undo-window <seconds>` (MSGR-11.51-IOS): the Chat folders Undo window for this
        /// launch, so the delete UI tests never race the production 5 s (`FolderStore.undoWindow`) on a loaded
        /// simulator.
        static let folderUndoWindowArgument = "-msgr-ui-test-folder-undo-window"

        /// The undo window the launch asks for: a whole number of seconds above zero, or nil (the production window).
        static func folderUndoWindow(arguments: [String] = ProcessInfo.processInfo.arguments) -> Duration? {
            guard let index = arguments.firstIndex(of: folderUndoWindowArgument),
                  arguments.indices.contains(index + 1),
                  let seconds = Int(arguments[index + 1]), seconds > 0
            else { return nil }
            return .seconds(seconds)
        }

        /// `-msgr-ui-test-reduce-motion` (MSGR-4.17-IOS): draw the typing row as Reduce Motion would, because XCUITest
        /// cannot turn the system setting on. Only ever read in a UI-test launch.
        static let reduceMotionArgument = "-msgr-ui-test-reduce-motion"

        /// Whether a UI-test launch asks for reduced motion.
        static func forcesReduceMotion(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            isActive(arguments: arguments) && arguments.contains(reduceMotionArgument)
        }

        /// Installs the typing row's reduced-motion override when the launch asks for it
        /// (`TypingIndicatorMotion.uiTestReducesMotion`, and MSGR-22.4-IOS's chat-row twin
        /// `ChatRowTypingMotion.uiTestReducesMotion`, MSGR-19.2-IOS's `InAppBannerMotion.uiTestReducesMotion` and
        /// MSGR-23.12-IOS's `StoryViewerMotion.uiTestReducesMotion`);
        /// every other launch leaves them off.
        @MainActor
        static func installReduceMotionOverride(arguments: [String] = ProcessInfo.processInfo.arguments) {
            let reduced = forcesReduceMotion(arguments: arguments)
            TypingIndicatorMotion.uiTestReducesMotion = reduced
            ChatRowTypingMotion.uiTestReducesMotion = reduced
            InAppBannerMotion.uiTestReducesMotion = reduced
            StoryViewerMotion.uiTestReducesMotion = reduced
            UITestPressProbe.install(arguments: arguments, reduceMotion: reduced)
        }

        private static func appLockValue(arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: appLockArgument), arguments.indices.contains(index + 1) else {
                return nil
            }
            return arguments[index + 1]
        }

        /// The `relock` launch's lock clock: the monotonic clock, moved past the grace period at every read, so any
        /// background stay (one read on entering, one on returning) exceeds it.
        @MainActor
        static func relockingClock() -> () -> ContinuousClock.Instant {
            let step = Duration.seconds(AppLockController.grace + 1)
            var skipped: Duration = .zero
            return {
                skipped += step
                return ContinuousClock.now + skipped
            }
        }

        /// The UI-test device owner: it can authenticate, refuses the FIRST evaluation (the one the lock screen asks
        /// for on appear, standing in for a cancelled Face ID sheet) and accepts every later one (the Unlock button).
        /// With `alternating` (the `relock` launch) it refuses every odd evaluation, so each time the lock screen
        /// reappears it stays up until Unlock is tapped.
        final class Authenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
            private let lock = NSLock()
            private let alternating: Bool
            private var evaluations = 0

            init(alternating: Bool = false) {
                self.alternating = alternating
            }

            func canAuthenticate() -> Bool {
                true
            }

            func authenticate(reason _: String) async -> Bool {
                lock.withLock {
                    evaluations += 1
                    return alternating ? evaluations.isMultiple(of: 2) : evaluations > 1
                }
            }
        }

        /// The UI-test registration lock: accepts every set and clear without a network.
        struct RegistrationLock: RegistrationLockSetting {
            func set(pin _: RegistrationLockPin) async throws {}

            func clear() async throws {}
        }

        /// The UI-test username service (MSGR-4.9-IOS), no network: reserving `n` holds `n.42`, confirm and delete
        /// succeed, and a lookup finds nobody, so New message shows "No one has that username". MSGR-4.19-IOS: the
        /// reserved nickname `taken` has no free number (`.noFreeDiscriminator`), so onboarding's availability is
        /// stubbed both ways.
        struct UsernameService: UsernameManaging {
            /// The one nickname this stub reports unavailable.
            static let unavailableNickname = "taken"

            func reserve(_ nickname: Nickname) async throws(UsernameFailure) -> UsernameReservation {
                guard nickname.value != Self.unavailableNickname else { throw .noFreeDiscriminator }
                guard let username = Username("\(nickname.value).42") else { throw .malformedResponse }
                return UsernameReservation(username: username, reservationToken: "ui-test")
            }

            func confirm(_ reservation: UsernameReservation) async throws(UsernameFailure) -> Username {
                reservation.username
            }

            func delete() async throws(UsernameFailure) {}

            func lookup(_: Username) async throws(UsernameFailure) -> String? {
                nil
            }
        }

        /// What the UI-test database is seeded with.
        enum ChatsFixture: String {
            /// The Main artboard's seven conversations, two folders and one message request.
            case artboard
            /// The same, without the message request.
            case artboardNoRequest = "artboard-no-request"
            /// The Conversation artboard's chat with Mara Okafor (`ConversationFixture`), besides Note to Self.
            case conversation
            /// The same chat with three pins (after a fourth released the oldest) and reactions (MSGR-5.7-IOS).
            case conversationPinned = "conversation-pinned"
            /// The same chat plus an incoming view-once photo, an incoming 42-second voice message (MSGR-5.5-IOS) and
            /// an incoming ordinary photo (MSGR-5.9-IOS), their bytes sealed into the throwaway attachment store.
            case conversationAttachments = "conversation-attachments"
            /// The same chat plus an incoming and an outgoing message with two web links each and a decoy message
            /// whose text only looks like links (`ConversationFixture.seedLinks`, MSGR-5.11-IOS).
            case conversationLinks = "conversation-links"
            /// The same chat, with Mara's fetched profile picture recorded (`ConversationFixture.seedPeerAvatar`,
            /// MSGR-2.15-IOS): her row and the header draw the picture instead of the initials.
            case conversationAvatar = "conversation-avatar"
            case conversationTimeGaps = "conversation-time-gaps" // MSGR-34.2-IOS, `ConversationFixture.seedTimeGaps`
            /// Nothing but Note to Self.
            case empty
            /// The Chat folders artboard (`ChatListFixture.seedFolders`, MSGR-4.18-IOS): Work with 6 chats and Family
            /// with 3, plus an unfiled chat and a request filed under Work that is never counted.
            case folders
            /// The Group artboard's "Tenants Union" (`GroupInfoFixture`, MSGR-6.3-IOS), besides Note to Self; its info
            /// screen is the in-memory `FixtureGroupManaging`.
            case group
            /// The iPad split view artboard (`ChatListFixture.seedSplitView`, MSGR-32.12-IOS): three folders.
            case split
        }

        /// The calendar the chat fixture is seeded and formatted in: Gregorian in the simulator's time zone.
        static var fixtureCalendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            return calendar
        }

        /// Whether the app was launched by a UI test. The shell then never opens the real database or calls the server:
        /// it builds no prekey lifecycle (no `PreKeyManager`, no client), and the chat list's database is a throwaway
        /// SQLCipher file in a fresh temporary directory (`openSeededDatabase`), never the simulator's `msgr.sqlite`.
        static func isActive(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            arguments.contains(argument)
        }

        /// The chat fixture the launch arguments ask for, or nil.
        static func chatsFixture(arguments: [String] = ProcessInfo.processInfo.arguments) -> ChatsFixture? {
            guard let index = arguments.firstIndex(of: chatsArgument), arguments.indices.contains(index + 1) else {
                return nil
            }
            return ChatsFixture(rawValue: arguments[index + 1])
        }

        /// The UI-test launch's attachment store root: a fresh temporary directory per process, never Application
        /// Support — or, with `-msgr-ui-test-store <name>` (MSGR-5.13-IOS), the pinned store's own `attachments`.
        static let attachmentRoot = pinnedStoreDirectory()?.appendingPathComponent("attachments", isDirectory: true)
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("msgr-ui-test-attachments-\(UUID().uuidString)", isDirectory: true)

        /// Opens a NEW encrypted database in a fresh temporary directory, keyed through `keychain` (the in-memory one),
        /// and seeds it with the requested chat fixture (attachment bytes go into `attachmentStore`). Never touches
        /// `MsgrDatabase.defaultURL()`. With `-msgr-ui-test-store <name>` the directory is that pinned throwaway one
        /// (`pinnedStoreDirectory`): a relaunch reopens the database it left, unseeded, so a UI test can assert what
        /// survives a restart (MSGR-5.13-IOS).
        static func openSeededDatabase(
            keychain: any KeychainStoring,
            attachmentStore: EncryptedAttachmentStore,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) throws(MsgrStorageError) -> MsgrDatabase {
            let directory = pinnedStoreDirectory(arguments: arguments) ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("msgr-ui-test-\(UUID().uuidString)", isDirectory: true)
            let url = directory.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false)
            let reopened = FileManager.default.fileExists(atPath: url.path)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw .couldNotOpenDatabase
            }
            let database = try MsgrDatabase.open(at: url, keychain: keychain)
            guard !reopened else { return database }
            let fixture = chatsFixture(arguments: arguments)
            if fixture == .artboard || fixture == .artboardNoRequest {
                let calendar = fixtureCalendar
                try ChatListFixture.seedArtboard(
                    into: ConversationStore(database: database),
                    now: ChatListFixture.artboardNow(calendar: calendar),
                    calendar: calendar,
                    includeRequest: fixture == .artboard
                )
            }
            if fixture == .folders {
                try ChatListFixture.seedFolders(
                    into: ConversationStore(database: database),
                    now: ChatListFixture.artboardNow(calendar: fixtureCalendar)
                )
            }
            if fixture == .group {
                try GroupInfoFixture.seed(
                    groups: GroupStore(database: database),
                    conversations: ConversationStore(database: database),
                    now: ConversationFixture.artboardNow(calendar: fixtureCalendar)
                )
                // MSGR-6.5-IOS: `-msgr-ui-test-add-members` adds Add members' 1:1 chats.
                try seedAddMembersPeople(into: database, arguments: arguments)
            }
            if let fixture {
                try seedConversation(fixture, into: database)
            }
            if fixture == .conversationAttachments {
                try seedAttachments(into: database, attachmentStore: attachmentStore)
            }
            // MSGR-18.2-IOS: `-msgr-ui-test-contact-profile` adds Mara's identity key (and her name / username).
            try seedContactProfile(into: database, arguments: arguments)
            try UITestConversationMessaging.seed(database, attachmentStore: attachmentStore)
            // MSGR-8.8-IOS: `-msgr-ui-test-calls history` adds call history in Mara's conversation.
            try UITestCallHistoryFixture.seedIfRequested(into: database, arguments: arguments)
            // MSGR-4.19-IOS: every seeded store is onboarded unless `-msgr-ui-test-onboarding` asks otherwise.
            try seedOnboarding(into: database, arguments: arguments)
            // MSGR-19.2-IOS: the banner fixture's visual captures may turn Block screenshots off.
            try UITestInAppBanner.seedScreenshotPreference(into: database, arguments: arguments)
            try UITestPressProbe.seedScreenshotPreference(database, fixture: fixture, arguments: arguments)
            try seedStories(into: database, arguments: arguments)
            // MSGR-28.4-IOS: `-msgr-ui-test-share text|image` adds one pending share for the seeded conversation.
            try seedShares(into: database, attachmentStore: attachmentStore, arguments: arguments)
            return database
        }

        /// The in-memory keychain the launch arguments ask for, or nil to use the real one.
        static func keychain(arguments: [String] = ProcessInfo.processInfo.arguments) -> (any KeychainStoring)? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return nil
            }
            switch arguments[index + 1] {
            case "empty":
                return InMemoryKeychain()
            case "registered", "locked-registered", "registered-linked":
                let keychain = InMemoryKeychain()
                // MSGR-32.15-IOS: `registered-linked` is a LINKED device's credential: device 4, the fixture's
                // "iPad", so the iPad's own-status card finds itself in the Linked devices fixture, not the phone (1).
                let credential = DeviceCredential(
                    aci: "00000000-0000-4000-8000-000000000001",
                    // MSGR-32.13-IOS: `-msgr-ui-test-initial-sync` links an iPad as device 2.
                    deviceId: arguments[index + 1] == "registered-linked" ? 4 : UITestInitialSync.deviceId(arguments),
                    password: "ui-test"
                )
                guard (try? CredentialStore(keychain: keychain).saveForUITests(credential: credential)) != nil else {
                    preconditionFailure("the UI-test registration could not be seeded")
                }
                if arguments.contains("-msgr-ui-test-in-app-banner") || arguments.contains("-msgr-ui-test-stories") {
                    guard (try? InAppBannerUITestRelay.installIdentity(in: keychain)) != nil else {
                        preconditionFailure("the encrypted banner fixture identity could not be seeded")
                    }
                }
                // MSGR-5.13-IOS: a pinned throwaway store must reopen across launches, so its (in-memory) keychain
                // holds the same test-only key every time. DEBUG UI-test launches only; never the real Keychain.
                if pinnedStoreDirectory(arguments: arguments) != nil {
                    guard (try? keychain.set(pinnedStoreKey, for: .dbKey)) != nil else {
                        preconditionFailure("the pinned UI-test store key could not be seeded")
                    }
                }
                #if canImport(UIKit)
                    if arguments[index + 1] == "locked-registered" {
                        return UITestLockedKeychain(backing: keychain)
                    }
                #endif
                return keychain
            default:
                return nil
            }
        }
    }

    /// The UI-test database's fixture seeding.
    private extension UITestLaunchMode {
        /// Mara's conversation for the fixtures that seed it: the artboard (`conversation`, and under
        /// `conversation-attachments`), with pins (`conversation-pinned`) or with links (`conversation-links`).
        static func seedConversation(
            _ fixture: ChatsFixture,
            into database: MsgrDatabase
        ) throws(MsgrStorageError) {
            let conversations = ConversationStore(database: database)
            let messages = MessageStore(database: database)
            switch fixture {
            case .conversation, .conversationAttachments, .conversationAvatar:
                try ConversationFixture.seed(
                    conversations: conversations,
                    messages: messages,
                    calendar: fixtureCalendar
                )
                if fixture == .conversationAvatar {
                    try ConversationFixture.seedPeerAvatar(UITestFixtureMedia.photo(), database: database)
                }
            case .conversationPinned:
                try ConversationFixture.seedPinned(
                    conversations: conversations,
                    messages: messages,
                    calendar: fixtureCalendar
                )
            case .conversationLinks:
                try ConversationFixture.seedLinks(
                    conversations: conversations,
                    messages: messages,
                    calendar: fixtureCalendar
                )
                // MSGR-5.13-IOS: the link-preview launch adds a received card.
                if UITestConversationMessaging.linkPreviewMode != nil {
                    try ConversationFixture.seedLinkPreview(messages: messages, calendar: fixtureCalendar)
                }
            case .conversationTimeGaps:
                try ConversationFixture.seedTimeGaps(conversations: conversations, calendar: fixtureCalendar)
            case .split:
                try seedSplitView(into: database)
            case .artboard, .artboardNoRequest, .empty, .folders, .group:
                break
            }
        }

        /// The `conversation-attachments` fixture's files: a view-once photo and a voice message, sealed into
        /// `attachmentStore` and attached to the seeded conversation.
        static func seedAttachments(
            into database: MsgrDatabase,
            attachmentStore: EncryptedAttachmentStore
        ) throws(MsgrStorageError) {
            guard let photo = try? attachmentStore.storeOutgoing(plaintext: UITestFixtureMedia.photo()),
                  let voice = try? attachmentStore.storeOutgoing(plaintext: UITestFixtureMedia.voice()),
                  let ordinaryPhoto = try? attachmentStore.storeOutgoing(plaintext:
                      ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-image-unavailable")
                          ? Data([0]) : UITestFixtureMedia.photo())
            else { throw .couldNotOpenDatabase }
            try ConversationFixture.seedAttachments(
                messages: MessageStore(database: database),
                calendar: fixtureCalendar,
                viewOncePhoto: photo,
                voice: voice
            )
            // MSGR-5.9-IOS: an ordinary stored photo, the thumbnail the image viewer opens.
            try ConversationFixture.seedPhoto(
                messages: MessageStore(database: database),
                calendar: fixtureCalendar,
                photo: ordinaryPhoto
            )
            UITestAttachmentProbe.recordViewOncePhoto(attachmentStore.url(for: photo.fileID))
        }
    }
#endif
