import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// A registered device: its Keychain (as `CredentialStore` writes it), its encrypted database and protocol store.
struct ProtocolParty {
    let keychain: InMemoryKeychain
    let databaseURL: URL
    let database: MsgrDatabase
    let store: MsgrSignalProtocolStore
    let identity: IdentityKeyPair

    /// The same Keychain and database file opened again, as a relaunch after a crash would.
    func reopened() throws -> ProtocolParty {
        let database = try MsgrDatabase.open(at: databaseURL, keychain: keychain)
        return ProtocolParty(
            keychain: keychain,
            databaseURL: databaseURL,
            database: database,
            store: MsgrSignalProtocolStore(database: database, keychain: keychain),
            identity: identity
        )
    }
}

/// A clock a test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    var milliseconds: Int64 {
        Int64(now.timeIntervalSince1970 * 1000)
    }

    func advance(hours: Double) {
        advance(seconds: hours * 3600)
    }

    func advance(seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }

    var clock: PreKeyClock {
        PreKeyClock { [self] in now }
    }
}

/// A backoff sleeper that never sleeps: it records each requested delay and, once `cancelAfter` delays were recorded,
/// throws `CancellationError` — the signal the manager's retry loop stops on.
final class RecordingSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    private let cancelAfter: Int?

    init(cancelAfter: Int? = nil) {
        self.cancelAfter = cancelAfter
    }

    var delays: [Duration] {
        lock.withLock { recorded }
    }

    var sleeper: UploadBackoff.Sleeper {
        { [self] delay in
            let count = lock.withLock {
                recorded.append(delay)
                return recorded.count
            }
            if let cancelAfter, count >= cancelAfter {
                throw CancellationError()
            }
        }
    }
}

enum ProtocolFixture {
    static let credential = DeviceCredential(aci: "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f", deviceId: 1, password: "pw")
    static let putKeys = "PUT /v1/keys"
    static let getCount = "GET /v1/keys/count"

    /// A new, empty, unique directory under the temporary directory; the caller removes it in tearDown.
    static func tempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MsgrProtocolTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A registered party with its own Keychain and database under `directory/name`.
    static func party(
        name: String = "device",
        in directory: URL,
        identity: IdentityKeyPair = IdentityKeyPair.generate()
    ) throws -> ProtocolParty {
        let keychain = InMemoryKeychain(seed: [
            KeychainItem.identityKeyPair.rawValue: identity.serialize(),
            KeychainItem.registrationId.rawValue: Data(String(UInt32.random(in: 1 ... 16380)).utf8),
        ])
        let partyDirectory = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: partyDirectory, withIntermediateDirectories: true)
        let url = partyDirectory.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false)
        let database = try MsgrDatabase.open(at: url, keychain: keychain)
        return ProtocolParty(
            keychain: keychain,
            databaseURL: url,
            database: database,
            store: MsgrSignalProtocolStore(database: database, keychain: keychain),
            identity: identity
        )
    }

    static func server() -> RouteStubURLProtocol.Server {
        RouteStubURLProtocol.makeServer(credential: credential)
    }

    static func manager(
        _ party: ProtocolParty,
        _ server: RouteStubURLProtocol.Server,
        clock: TestClock = TestClock(),
        sleeper: RecordingSleeper = RecordingSleeper()
    ) -> PreKeyManager {
        PreKeyManager(store: party.store, client: server.client, clock: clock.clock, sleep: sleeper.sleeper)
    }

    static let accepted = RouteResponse(status: 204, body: Data())

    static func count(oneTime: Int, pqOneTime: Int) -> RouteResponse {
        .json(200, #"{"oneTime":\#(oneTime),"pqOneTime":\#(pqOneTime)}"#)
    }

    static func serverError(_ status: Int, code: String) -> RouteResponse {
        .json(status, #"{"error":{"code":"\#(code)","message":"m","requestId":"r"}}"#)
    }

    /// The `PreKeyUpload` bodies the server received, in order.
    static func uploads(_ server: RouteStubURLProtocol.Server) throws -> [PreKeyUpload] {
        try server.requests(putKeys).map { request in
            try MsgrWire.makeDecoder().decode(PreKeyUpload.self, from: XCTUnwrap(request.httpBody))
        }
    }

    /// Every key id an upload carries, across all four kinds.
    static func ids(_ upload: PreKeyUpload) -> [Int] {
        [upload.signedPreKey.keyId, upload.pqLastResortPreKey.keyId]
            + upload.oneTimePreKeys.map(\.keyId)
            + upload.pqOneTimePreKeys.map(\.keyId)
    }

    /// The number of rows `sql` (a `SELECT count(*)`) counts.
    static func rows(_ database: MsgrDatabase, _ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try database.queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
    }
}
