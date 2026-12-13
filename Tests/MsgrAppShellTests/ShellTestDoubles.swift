import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage
import XCTest

/// A `NotificationAuthorizing` with a scripted status that records every prompt (MSGR-2.9-IOS).
final class ScriptedAuthorizer: NotificationAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var current: NotificationAuthorization
    private var prompts = 0

    init(_ status: NotificationAuthorization) {
        current = status
    }

    var requestCount: Int {
        lock.withLock { prompts }
    }

    var status: NotificationAuthorization {
        lock.withLock { current }
    }

    func status() async -> NotificationAuthorization {
        lock.withLock { current }
    }

    func requestAlertSound() async -> Bool {
        lock.withLock {
            prompts += 1
            if current == .notDetermined {
                current = .authorized
            }
            return current == .authorized
        }
    }
}

/// A `NewMessageNotifying` that records every title, preview and route it was asked to show.
final class RecordingNotifier: NewMessageNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [String] = []
    private var bodies: [String?] = []
    private var routed: [String] = []
    private var quiet: [Bool] = []
    private var withdrawn: [String] = []

    var withdrawnMessageIDs: [String] {
        lock.withLock { withdrawn }
    }

    /// Whether each notification was asked to post without a sound (MSGR-4.24-IOS: an alert wake's later banners).
    var silents: [Bool] {
        lock.withLock { quiet }
    }

    var messageIDs: [String] {
        lock.withLock { routed }
    }

    var titles: [String] {
        lock.withLock { shown }
    }

    /// The preview of each notification, nil where the generic body was asked for.
    var previews: [String?] {
        lock.withLock { bodies }
    }

    @discardableResult
    func notify(title: String, preview: String?, messageID: String, silent: Bool) async -> Bool {
        lock.withLock {
            shown.append(title)
            bodies.append(preview)
            routed.append(messageID)
            quiet.append(silent)
        }
        return true
    }

    func withdraw(messageID: String) {
        lock.withLock { withdrawn.append(messageID) }
    }
}

/// MSGR-20.8-IOS: a fake `MessageSounding` player that records every cue. `incomingPlayed(_:)` hands out an expectation
/// fulfilled by the first incoming cue (at once when one already played), and `outgoingPlayed(_:times:)`
/// (MSGR-20.2-IOS) one fulfilled once `times` outgoing cues played, so a test waits on the cue's own signal, bounded
/// and named — never on a sleep.
final class RecordingMessageSounds: MessageSounding, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming = 0
    private var outgoing = 0
    private var waiters: [XCTestExpectation] = []
    private var outgoingWaiters: [(expectation: XCTestExpectation, times: Int)] = []

    var incomingCount: Int {
        lock.withLock { incoming }
    }

    var outgoingCount: Int {
        lock.withLock { outgoing }
    }

    func incomingPlayed(_ description: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: description)
        let alreadyPlayed = lock.withLock {
            if incoming == 0 {
                waiters.append(expectation)
            }
            return incoming > 0
        }
        if alreadyPlayed {
            expectation.fulfill()
        }
        return expectation
    }

    func playIncoming() async {
        let ready = lock.withLock {
            incoming += 1
            defer { waiters = [] }
            return waiters
        }
        ready.forEach { $0.fulfill() }
    }

    func outgoingPlayed(_ description: String, times: Int = 1) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: description)
        let reached = lock.withLock {
            if outgoing < times {
                outgoingWaiters.append((expectation, times))
            }
            return outgoing >= times
        }
        if reached {
            expectation.fulfill()
        }
        return expectation
    }

    func playOutgoing() async {
        let ready = lock.withLock {
            outgoing += 1
            let count = outgoing
            let due = outgoingWaiters.filter { $0.times <= count }
            outgoingWaiters.removeAll { $0.times <= count }
            return due.map(\.expectation)
        }
        ready.forEach { $0.fulfill() }
    }
}

/// MSGR-20.8-IOS: a monotonic instant the test moves by hand, readable from any isolation (the cue's coalescing clock).
final class SoundTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = ContinuousClock.now

    var now: ContinuousClock.Instant {
        lock.withLock { current }
    }

    func advance(_ duration: Duration) {
        lock.withLock { current = current.advanced(by: duration) }
    }
}

/// Every delay a sleeper was asked for; `throws` makes each sleep fail (a cancelled wait).
final class RecordingSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var delays: [Duration] = []
    private let fails: Bool

    init(fails: Bool = false) {
        self.fails = fails
    }

    var slept: [Duration] {
        lock.withLock { delays }
    }

    var sleeper: UploadBackoff.Sleeper {
        { [self] delay in
            lock.withLock { delays.append(delay) }
            if fails {
                throw CancellationError()
            }
        }
    }
}

/// A registered device's real stores on a temp encrypted database, for the shell's delivery and profile tests.
struct ShellFixture {
    let directory: URL
    let keychain: InMemoryKeychain
    let launch: LaunchDatabase
    let database: MsgrDatabase
    let server: RouteStubURLProtocol.Server
    let credential: DeviceCredential

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ShellFixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keychain = InMemoryKeychain(seed: [
            KeychainItem.identityKeyPair.rawValue: IdentityKeyPair.generate().serialize(),
            KeychainItem.registrationId.rawValue: Data("4711".utf8),
        ])
        self.keychain = keychain
        let url = directory.appendingPathComponent(MsgrDatabase.fileName)
        let database = try MsgrDatabase.open(at: url, keychain: keychain)
        self.database = database
        launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "pw")
        server = RouteStubURLProtocol.makeServer(credential: credential)
    }

    /// The profile parts `ProfileHub` would build, over this fixture's database and stub server.
    func profileParts() throws -> ProfileHub.Parts {
        let profiles = ProfileStore(database: database)
        try profiles.ensureLocalProfileKey()
        let peers = PeerProfileStore(database: database)
        return ProfileHub.Parts(
            profiles: profiles,
            peers: peers,
            // MSGR-33.7-IOS: these parts are for suites that are not about the screenshot flag (nil = unreadable).
            manager: ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: { nil }),
            refresher: ProfileRefresher(peers: peers, client: server.client),
            discoverability: DiscoverabilitySync(
                preferences: PreferencesStore(database: database),
                client: server.client
            )
        )
    }

    /// Delivery parts over the real stores (the coordinator has no socket; its drains hit the stub).
    func deliveryParts(profiles: ProfileHub.Parts?) -> DeliveryModel.Parts {
        let store = MsgrSignalProtocolStore(database: database, keychain: keychain)
        let messages = MessageStore(database: database)
        let processor = EnvelopeProcessor(
            store: store,
            messages: messages,
            sender: MessageSender(store: store, messages: messages, client: server.client),
            localAci: credential.aci,
            localDeviceId: credential.deviceId
        )
        let coordinator = DeliveryCoordinator(
            processor: processor,
            messages: messages,
            client: server.client,
            profiles: profiles?.refresher
        )
        return DeliveryModel.Parts(coordinator: coordinator, messages: messages, profiles: profiles)
    }

    /// Removes the directory. The database is deliberately NOT closed: a delivery or profile task a test started may
    /// still read it, and GRDB traps on a closed connection; the queue is released with the fixture.
    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
