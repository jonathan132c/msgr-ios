import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-11.218-IOS (a MSGR-31.12-IOS review nit): the camera's safety number scan (`LiveSafetyNumbers.match`) over a
/// real encrypted temp database reads the Keychain identity ONCE per scan, compares only accepted, unblocked direct
/// chats (at most `scanLimit`), writes nothing, and keeps MSGR-31.12-IOS's results.
final class LiveSafetyNumbersScanTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveSafetyNumbersScanTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: One identity read

    /// Three peers with keys, a code matching none: the local identity key is read exactly once.
    func testTheLocalIdentityKeyIsReadOncePerScan() async throws {
        let device = try makeDevice()
        for _ in 0 ..< 3 {
            try device.addPeer()
        }
        device.keychain.resetIdentityReads()

        let result = await device.scanner.match(scanned: Data([0x01, 0x02, 0x03]))

        XCTAssertEqual(result, .noMatch)
        XCTAssertEqual(device.keychain.identityReads, 1, "the scan re-read the local identity key per conversation")
    }

    // MARK: Results (unchanged)

    /// The peer's own code matches and names the chat; a match writes no verified flag.
    func testAMatchNamesItsContactAndWritesNothing() async throws {
        let device = try makeDevice()
        try device.addPeer()
        let bob = try device.addPeer(title: "Bob")
        let before = try device.protocolStore.contactTrust(forName: bob.aci)
        let code = try device.code(of: bob)

        let result = await device.scanner.match(scanned: code)

        XCTAssertEqual(result, .match(name: "Bob"))
        XCTAssertEqual(try device.protocolStore.contactTrust(forName: bob.aci), before, "the scan wrote")
    }

    /// An untitled match falls back to the conversation screen's unknown name.
    func testAnUntitledMatchReadsTheUnknownName() async throws {
        let device = try makeDevice()
        let peer = try device.addPeer()
        let code = try device.code(of: peer)

        let result = await device.scanner.match(scanned: code)

        XCTAssertEqual(result, .match(name: ConversationPresenter.unknownName))
    }

    /// A blocked chat, a message request and a peer without a stored key are never a match.
    func testOnlyAcceptedUnblockedDirectChatsWithAKeyCanMatch() async throws {
        let device = try makeDevice()
        let blocked = try device.addPeer(title: "Blocked")
        try ConversationStore(database: device.database).setBlocked(true, conversationID: blocked.conversationID)
        let request = try device.addPeer(title: "Request", request: true)
        let keyless = try device.addPeer(title: "Keyless", storesKey: false)

        for peer in [blocked, request, keyless] {
            let code = try device.code(of: peer)
            let result = await device.scanner.match(scanned: code)
            XCTAssertEqual(result, .noMatch, peer.title ?? "")
        }
    }

    /// Past `scanLimit` direct chats with no match the comparison did not run against everyone: `.unavailable`, never
    /// `.noMatch`; at the limit it is `.noMatch`.
    func testMoreChatsThanTheScanLimitWithoutAMatchIsUnavailable() async throws {
        let device = try makeDevice()
        for _ in 0 ..< LiveSafetyNumbers.scanLimit {
            try device.addPeer(storesKey: false)
        }
        let atLimit = await device.scanner.match(scanned: Data([0x01]))
        try device.addPeer(storesKey: false)

        let pastLimit = await device.scanner.match(scanned: Data([0x01]))

        XCTAssertEqual(atLimit, .noMatch)
        XCTAssertEqual(pastLimit, .unavailable)
    }

    /// A store that cannot be opened is `.unavailable`.
    func testAnUnreadableStoreIsUnavailable() async {
        let scanner = LiveSafetyNumbers(
            database: LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in throw .readFailed },
            keychain: InMemoryKeychain(),
            credential: DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "pw")
        )

        let result = await scanner.match(scanned: Data([0x01]))

        XCTAssertEqual(result, .unavailable)
    }

    /// An unreadable local identity compares nothing, exactly as before MSGR-11.218-IOS (each per-chat compare failed):
    /// `.noMatch` within `scanLimit`, never `.unavailable`.
    func testAnUnreadableIdentityIsNoMatch() async throws {
        let device = try makeDevice()
        try device.addPeer()
        device.keychain.failIdentityReads()

        let result = await device.scanner.match(scanned: Data([0x01]))

        XCTAssertEqual(result, .noMatch)
    }

    /// No candidate chats: `.noMatch` without reading the Keychain identity at all.
    func testNoCandidatesReadsNoIdentity() async throws {
        let device = try makeDevice()
        device.keychain.resetIdentityReads()

        let result = await device.scanner.match(scanned: Data([0x01]))

        XCTAssertEqual(result, .noMatch)
        XCTAssertEqual(device.keychain.identityReads, 0)
    }

    // MARK: Fixture

    private func makeDevice() throws -> ScanDevice {
        let directory = try XCTUnwrap(directory)
        let identity = IdentityKeyPair.generate()
        let keychain = CountingKeychain(seed: [
            KeychainItem.identityKeyPair.rawValue: identity.serialize(),
            KeychainItem.registrationId.rawValue: Data("4711".utf8),
        ])
        let url = directory.appendingPathComponent(MsgrDatabase.fileName)
        let database = try MsgrDatabase.open(at: url, keychain: keychain)
        let credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "pw")
        return ScanDevice(
            keychain: keychain,
            database: database,
            identity: identity,
            credential: credential,
            scanner: LiveSafetyNumbers(
                database: LaunchDatabase { () throws(MsgrStorageError) in database },
                keychain: keychain,
                credential: credential
            )
        )
    }
}

/// One peer: its chat and the identity whose code it would show.
private struct ScanPeer {
    let aci: String
    let conversationID: String
    let title: String?
    let identity: IdentityKeyPair
}

/// This device: a registered Keychain that counts identity reads, its encrypted database and the scanner under test.
private struct ScanDevice {
    let keychain: CountingKeychain
    let database: MsgrDatabase
    let identity: IdentityKeyPair
    let credential: DeviceCredential
    let scanner: LiveSafetyNumbers

    var protocolStore: MsgrSignalProtocolStore {
        MsgrSignalProtocolStore(database: database, keychain: keychain)
    }

    /// A direct chat with a new peer (accepted unless `request`), titled `title`, its key stored unless `storesKey`.
    @discardableResult
    func addPeer(title: String? = nil, request: Bool = false, storesKey: Bool = true) throws -> ScanPeer {
        let aci = UUID().uuidString.lowercased()
        let id = UUID().uuidString.lowercased()
        try ConversationStore(database: database).insertConversation(
            NewConversation(id: id, kind: .direct, title: title, recipientAci: aci, isMessageRequest: request)
        )
        let identity = IdentityKeyPair.generate()
        if storesKey {
            _ = try protocolStore.saveIdentity(
                identity.identityKey, for: ProtocolAddress(name: aci, deviceId: 1), context: NullContext()
            )
        }
        return ScanPeer(aci: aci, conversationID: id, title: title, identity: identity)
    }

    /// The scannable fingerprint `peer`'s phone shows for this device (its side of the safety number QR code).
    func code(of peer: ScanPeer) throws -> Data {
        try NumericFingerprintGenerator(iterations: 5200).create(
            version: 2,
            localIdentifier: Self.identifier(peer.aci),
            localKey: peer.identity.publicKey,
            remoteIdentifier: Self.identifier(credential.aci),
            remoteKey: identity.publicKey
        ).scannable.encoding
    }

    private static func identifier(_ aci: String) throws -> Data {
        let uuid = try XCTUnwrap(UUID(uuidString: aci))
        return withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }
}

/// An in-memory Keychain counting reads of the identity key pair.
private final class CountingKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let inner: InMemoryKeychain
    private var reads = 0
    private var identityFails = false

    init(seed: [String: Data]) {
        inner = InMemoryKeychain(seed: seed)
    }

    var identityReads: Int {
        lock.withLock { reads }
    }

    func resetIdentityReads() {
        lock.withLock { reads = 0 }
    }

    /// Every later read of the identity key pair throws, as an unreadable Keychain item would.
    func failIdentityReads() {
        lock.withLock { identityFails = true }
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        try inner.set(data, account: account)
    }

    func get(account: String) throws(KeychainError) -> Data? {
        if account == KeychainItem.identityKeyPair.rawValue {
            let fails = lock.withLock {
                reads += 1
                return identityFails
            }
            if fails {
                throw .unexpectedStatus(-25308)
            }
        }
        return try inner.get(account: account)
    }

    func delete(account: String) throws(KeychainError) {
        try inner.delete(account: account)
    }
}
