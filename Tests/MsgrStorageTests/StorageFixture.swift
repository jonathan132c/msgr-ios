import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// One side of a conversation: its Keychain, database, store and address.
struct Party {
    let keychain: InMemoryKeychain
    let database: MsgrDatabase
    let store: MsgrSignalProtocolStore
    let address: ProtocolAddress
    let identity: IdentityKeyPair
    let registrationId: UInt32
}

/// The builders the storage suites share.
enum Fixture {
    /// A new, empty, unique directory under the temporary directory; the caller removes it in tearDown.
    static func tempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MsgrStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// `msgr.sqlite` inside `directory` (not created).
    static func databaseURL(in directory: URL) -> URL {
        directory.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false)
    }

    /// An `InMemoryKeychain` holding a registration the way `CredentialStore.save` writes it: the identity pair as
    /// `IdentityKeyPair.serialize()` and the registration id as decimal UTF-8.
    static func registeredKeychain(
        identity: IdentityKeyPair = IdentityKeyPair.generate(),
        registrationId: UInt32 = 4711
    ) -> InMemoryKeychain {
        InMemoryKeychain(seed: [
            KeychainItem.identityKeyPair.rawValue: identity.serialize(),
            KeychainItem.registrationId.rawValue: Data(String(registrationId).utf8),
        ])
    }

    /// A registered party with its own Keychain and database in `directory`.
    static func party(name: String, deviceId: UInt32 = 1, in directory: URL) throws -> Party {
        let identity = IdentityKeyPair.generate()
        let registrationId = UInt32.random(in: 1 ... 16380)
        let keychain = registeredKeychain(identity: identity, registrationId: registrationId)
        let partyDirectory = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: partyDirectory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(at: databaseURL(in: partyDirectory), keychain: keychain)
        return try Party(
            keychain: keychain,
            database: database,
            store: MsgrSignalProtocolStore(database: database, keychain: keychain),
            address: ProtocolAddress(name: name, deviceId: deviceId),
            identity: identity,
            registrationId: registrationId
        )
    }

    /// The number of rows `sql` (a `SELECT count(*)`) counts.
    static func count(_ database: MsgrDatabase, _ sql: String, _ arguments: StatementArguments) throws -> Int {
        try database.queue.read { db in
            try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0
        }
    }
}
