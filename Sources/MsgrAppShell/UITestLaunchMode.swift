#if DEBUG
    import Foundation
    import MsgrAPI
    import MsgrChatsFeature
    import MsgrConversationFeature
    import MsgrCore
    import MsgrRegistration
    import MsgrSecurity
    import MsgrSettingsFeature
    import MsgrStorage

    /// DEBUG builds only: lets a UI test pick the app's keychain with a launch argument, so it can show registration
    /// (`-msgr-ui-test-keychain empty`) or the tab shell (`-msgr-ui-test-keychain registered`) without a server and
    /// without touching the simulator's real Keychain, and seed the chat list (`-msgr-ui-test-chats artboard`,
    /// `artboard-no-request`, `conversation`, `group` or `empty`) in a throwaway database. The whole file is compiled
    /// out of
    /// Release, so no
    /// launch argument can bypass `MsgrKeychain` or the real database in a shipped build.
    enum UITestLaunchMode {
        static let argument = "-msgr-ui-test-keychain"
        static let chatsArgument = "-msgr-ui-test-chats"
        /// `-msgr-ui-test-app-lock locked`: the launch starts behind the app lock (MSGR-4.8-IOS).
        static let appLockArgument = "-msgr-ui-test-app-lock"

        /// Whether the launch asks to start locked.
        static func forcesAppLock(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard let index = arguments.firstIndex(of: appLockArgument), arguments.indices.contains(index + 1) else {
                return false
            }
            return arguments[index + 1] == "locked"
        }

        /// The UI-test device owner: it can authenticate, refuses the FIRST evaluation (the one the lock screen asks
        /// for on appear, standing in for a cancelled Face ID sheet) and accepts every later one (the Unlock button).
        final class Authenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
            private let lock = NSLock()
            private var evaluations = 0

            func canAuthenticate() -> Bool {
                true
            }

            func authenticate(reason _: String) async -> Bool {
                lock.withLock {
                    evaluations += 1
                    return evaluations > 1
                }
            }
        }

        /// The UI-test registration lock: accepts every set and clear without a network.
        struct RegistrationLock: RegistrationLockSetting {
            func set(pin _: RegistrationLockPin) async throws {}

            func clear() async throws {}
        }

        /// The UI-test username service (MSGR-4.9-IOS), no network: reserving `n` holds `n.42`, confirm and delete
        /// succeed, and a lookup finds nobody, so New message shows "No one has that username".
        struct UsernameService: UsernameManaging {
            func reserve(_ nickname: Nickname) async throws(UsernameFailure) -> UsernameReservation {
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
            /// Nothing but Note to Self.
            case empty
            /// The Group artboard's "Tenants Union" (`GroupInfoFixture`, MSGR-6.3-IOS), besides Note to Self; its info
            /// screen is the in-memory `FixtureGroupManaging`.
            case group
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

        /// Opens a NEW encrypted database in a fresh temporary directory, keyed through `keychain` (the in-memory one),
        /// and seeds it with the requested chat fixture. Never touches `MsgrDatabase.defaultURL()`.
        static func openSeededDatabase(
            keychain: any KeychainStoring,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) throws(MsgrStorageError) -> MsgrDatabase {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("msgr-ui-test-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw .couldNotOpenDatabase
            }
            let database = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false),
                keychain: keychain
            )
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
            if fixture == .group {
                try GroupInfoFixture.seed(
                    groups: GroupStore(database: database),
                    conversations: ConversationStore(database: database),
                    now: ConversationFixture.artboardNow(calendar: fixtureCalendar)
                )
            }
            if fixture == .conversation {
                try ConversationFixture.seed(
                    conversations: ConversationStore(database: database),
                    messages: MessageStore(database: database),
                    calendar: fixtureCalendar
                )
            }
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
            case "registered":
                let keychain = InMemoryKeychain()
                let credential = DeviceCredential(
                    aci: "00000000-0000-4000-8000-000000000001",
                    deviceId: 1,
                    password: "ui-test"
                )
                guard (try? CredentialStore(keychain: keychain).saveForUITests(credential: credential)) != nil else {
                    preconditionFailure("the UI-test registration could not be seeded")
                }
                return keychain
            default:
                return nil
            }
        }
    }
#endif
