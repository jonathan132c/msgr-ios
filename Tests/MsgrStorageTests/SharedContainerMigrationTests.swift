import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.21-IOS AC6 (files half): an existing install's database and attachments move from Application Support into
/// the App Group container with every conversation intact; a re-run is a no-op; a run that died midway converges
/// without losing or duplicating anything.
final class SharedContainerMigrationTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func roots() throws -> (legacy: URL, shared: URL) {
        let directory = try XCTUnwrap(directory)
        let legacy = directory.appendingPathComponent("Application Support", isDirectory: true)
        let shared = directory.appendingPathComponent("group.com.jonathanecole.msgr", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        return (legacy, shared)
    }

    /// An old-layout install: a real encrypted database with a conversation and a message, two sealed attachment
    /// files and a file in the outbox.
    private func seedLegacyInstall(in legacy: URL, keychain: InMemoryKeychain) throws -> String {
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: legacy), keychain: keychain)
        let conversation = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        _ = try MessageStore(database: database).insertOutgoing(
            conversationID: conversation, body: "kept across the move", quote: nil, timestamp: 1000
        )
        try database.close()
        let attachments = legacy.appendingPathComponent("attachments/outbox", isDirectory: true)
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        try Data("sealed-a".utf8).write(to: legacy.appendingPathComponent("attachments/\(UUID().uuidString)"))
        try Data("sealed-b".utf8).write(to: legacy.appendingPathComponent("attachments/\(UUID().uuidString)"))
        try Data("outgoing".utf8).write(to: attachments.appendingPathComponent(UUID().uuidString))
        return conversation
    }

    private func tree(_ root: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        while let url = enumerator?.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == false else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count))
            files[relative] = try Data(contentsOf: url)
        }
        return files
    }

    func testTheDatabaseAndAttachmentsMoveIntoTheContainerWithEveryConversationIntact() throws {
        let (legacy, shared) = try roots()
        let keychain = InMemoryKeychain()
        let conversation = try seedLegacyInstall(in: legacy, keychain: keychain)
        let before = try tree(legacy)

        try SharedContainerMigrator(legacyRoot: legacy, sharedRoot: shared).migrate()

        XCTAssertEqual(try tree(shared), before, "every file must arrive byte for byte")
        XCTAssertEqual(try tree(legacy), [:], "nothing may stay behind in Application Support")
        let database = try MsgrDatabase.open(at: SharedContainer.databaseURL(in: shared), keychain: keychain)
        XCTAssertEqual(
            try MessageStore(database: database).snapshot(conversationID: conversation).messages.compactMap(\.body),
            ["kept across the move"]
        )
    }

    func testReRunningTheMigrationIsANoOp() throws {
        let (legacy, shared) = try roots()
        _ = try seedLegacyInstall(in: legacy, keychain: InMemoryKeychain())
        try SharedContainerMigrator(legacyRoot: legacy, sharedRoot: shared).migrate()
        let migrated = try tree(shared)

        let again = try SharedContainerMigrator(legacyRoot: legacy, sharedRoot: shared).migrate()

        XCTAssertEqual(again.moved, [])
        XCTAssertEqual(again.removedStale, [])
        XCTAssertEqual(try tree(shared), migrated, "a second run must neither copy nor delete anything")
    }

    /// A run that died after its destination was complete but before the source was removed: the destination wins,
    /// the stale source goes, and nothing is duplicated or overwritten.
    func testARunThatDiedBeforeRemovingItsSourceConvergesWithoutDuplicates() throws {
        let (legacy, shared) = try roots()
        _ = try seedLegacyInstall(in: legacy, keychain: InMemoryKeychain())
        let expected = try tree(legacy)
        // Both copies of the database exist; an attachment exists on both sides too.
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: Fixture.databaseURL(in: legacy),
            to: SharedContainer.databaseURL(in: shared)
        )

        let report = try SharedContainerMigrator(legacyRoot: legacy, sharedRoot: shared).migrate()

        XCTAssertEqual(report.removedStale, [MsgrDatabase.fileName])
        XCTAssertEqual(try tree(shared), expected)
        XCTAssertEqual(try tree(legacy), [:])
    }

    /// A copy an earlier run left half-written under the staging name is never trusted: it is redone from the source.
    func testAHalfWrittenStagingCopyIsDiscardedAndRedone() throws {
        let (legacy, shared) = try roots()
        _ = try seedLegacyInstall(in: legacy, keychain: InMemoryKeychain())
        let expected = try tree(legacy)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let staging = shared.appendingPathComponent(MsgrDatabase.fileName + SharedContainerMigrator.stagingSuffix)
        try Data("torn".utf8).write(to: staging)

        try SharedContainerMigrator(legacyRoot: legacy, sharedRoot: shared).migrate()

        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(try tree(shared), expected)
    }

    func testAFreshInstallHasNothingToMove() throws {
        let (legacy, shared) = try roots()

        let report = try SharedContainerMigrator(legacyRoot: legacy, sharedRoot: shared).migrate()

        XCTAssertEqual(report.moved, [])
        XCTAssertEqual(try tree(shared), [:])
    }

    func testNoContainerIsALoudErrorNeverAFallback() {
        XCTAssertThrowsError(try SharedContainer.url(resolve: { _ in nil })) { error in
            XCTAssertEqual(error as? MsgrStorageError, .sharedContainerUnavailable)
        }
    }

    /// The extension never creates the database: an empty one would sit where the app's migration moves the real one.
    func testOpenExistingNeverCreatesTheDatabase() throws {
        let (_, shared) = try roots()
        let url = SharedContainer.databaseURL(in: shared)

        XCTAssertThrowsError(try MsgrDatabase.openExisting(at: url, keychain: InMemoryKeychain())) { error in
            XCTAssertEqual(error as? MsgrStorageError, .databaseMissing)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
