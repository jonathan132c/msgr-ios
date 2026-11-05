import Foundation
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-9.4-IOS AC4: the cross-client archive vectors.
///
/// - The MSGR-9.2-ANDROID archive-line vector (copied verbatim into docs/secure-backups.md) decodes through the strict
///   schema and re-encodes BYTE-FOR-BYTE, so both clients write the same lines.
/// - The committed fixture (Tests/Fixtures/backup-archive-v1.bin + .jsonl, docs/secure-backups.md "Fixture") is the
///   seeded store's archive under the vector archive key and nonce 0x55 × 12: it opens with that key and its first 12
///   bytes, gunzips to exactly the .jsonl, every line passes the schema, and the writer still produces those lines
///   from the same seed. Checked in the DECODE direction only: gzip bytes may differ across OS versions.
///
/// Regenerating: delete both fixture files and run this suite once; it writes them and fails, asking for a re-run.
final class BackupArchiveFixtureTests: XCTestCase {
    private static var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var binURL: URL {
        repository.appendingPathComponent("Tests/Fixtures/backup-archive-v1.bin", isDirectory: false)
    }

    private static var linesURL: URL {
        repository.appendingPathComponent("Tests/Fixtures/backup-archive-v1.jsonl", isDirectory: false)
    }

    private var directory: URL?

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupArchiveFixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directory = root
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The doc's ```jsonl backup-vector=archive-lines block.
    static func androidVectorLines() throws -> [String] {
        let doc = repository.appendingPathComponent("docs/secure-backups.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: "```jsonl backup-vector=archive-lines\\n([\\s\\S]*?)```")
        let match = try XCTUnwrap(
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            "docs/secure-backups.md lost its archive-line vector"
        )
        let block = try String(text[XCTUnwrap(Range(match.range(at: 1), in: text))])
        return block.split(separator: "\n").map(String.init)
    }

    func testTheAndroidArchiveLinesDecodeAndReEncodeByteForByte() throws {
        let lines = try Self.androidVectorLines()
        XCTAssertEqual(lines.count, 7)
        for line in lines {
            let record = try XCTUnwrap(BackupArchiveRecord(line: line), "refused: \(line)")
            XCTAssertEqual(record.line, line, "iOS writes this record differently from Android")
        }
        guard case let .message(photo) = BackupArchiveRecord(line: lines[4]) else { return XCTFail("not a message") }
        XCTAssertEqual(photo.attachments.first?.size, 48213)
        XCTAssertNil(photo.body)
    }

    func testTheStrictSchemaRefusesUnknownMissingAndMistypedFields() {
        let refused = [
            #"{"v":2,"createdAt":1,"tier":"free"}"#,
            #"{"createdAt":1,"tier":"free"}"#,
            #"{"v":1,"createdAt":1,"tier":"gold"}"#,
            #"{"t":"pin","conversationId":"c1","targetTimestamp":1}"#,
            #"{"t":"pin","conversationId":"c1","targetTimestamp":1,"targetAuthorAci":"a","extra":true}"#,
            #"{"t":"pin","conversationId":"c1","targetTimestamp":"1","targetAuthorAci":"a"}"#,
            #"{"t":"conversation","id":"c","kind":"direct","title":"x","pinned":1,"muted":false,"timerSeconds":0}"#,
            #"{"t":"message","conversationId":"c","senderAci":"a","timestamp":1,"status":"lost"}"#,
            #"{"t":"settings","readReceipts":true}"#,
        ]
        for line in refused {
            XCTAssertNil(BackupArchiveRecord(line: line), line)
        }
    }

    func testTheCommittedFixtureOpensToItsLinesAndTheWriterStillProducesThem() throws {
        let root = try XCTUnwrap(directory)
        let database = try BackupArchiveSeed.database(in: root.appendingPathComponent("seed", isDirectory: true))
        let writer = BackupArchiveWriter(store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci)
        var produced = ""
        try writer.write(createdAt: BackupArchiveSeed.createdAt, tier: .free) { produced += $0 }

        guard FileManager.default.fileExists(atPath: Self.binURL.path),
              FileManager.default.fileExists(atPath: Self.linesURL.path)
        else {
            try writeFixture(database: database, lines: produced)
            return XCTFail("the fixture was missing and has been written; run the suite again")
        }

        let expected = try String(contentsOf: Self.linesURL, encoding: .utf8)
        XCTAssertEqual(produced, expected, "the writer no longer produces the committed fixture's lines")
        let object = try Data(contentsOf: Self.binURL)
        XCTAssertEqual(object.prefix(12), BackupArchiveSeed.nonce)
        let opened = try GzipStream.decompress(BackupArchive.open(object, key: BackupArchiveSeed.archiveKey))
        XCTAssertEqual(opened, Data(expected.utf8))
        let lines = expected.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 1 + 4 + BackupArchiveSeed.archivedMessages + 2 + 1)
        let header = BackupArchiveRecord(line: lines[0])
        XCTAssertEqual(header, .header(createdAt: BackupArchiveSeed.createdAt, tier: .free))
        for line in lines {
            XCTAssertNotNil(BackupArchiveRecord(line: line), line)
        }
    }

    func testAFlippedFixtureByteFailsAuthentication() throws {
        guard FileManager.default.fileExists(atPath: Self.binURL.path) else {
            throw XCTSkip("the fixture is written by the committed-fixture test")
        }
        var object = try Data(contentsOf: Self.binURL)
        object[object.count / 2] ^= 0x80
        XCTAssertThrowsError(try BackupArchive.open(object, key: BackupArchiveSeed.archiveKey)) { error in
            XCTAssertEqual(error as? AttachmentCipherError, .authenticationFailed)
        }
    }

    private func writeFixture(database: MsgrDatabase, lines: String) throws {
        try FileManager.default.createDirectory(
            at: Self.binURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporary = try XCTUnwrap(directory).appendingPathComponent("fixture.bin", isDirectory: false)
        _ = try BackupArchive.build(
            writer: BackupArchiveWriter(store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci),
            createdAt: BackupArchiveSeed.createdAt,
            tier: .free,
            sealing: BackupArchiveSeed.sealing,
            to: temporary
        )
        try Data(contentsOf: temporary).write(to: Self.binURL)
        try Data(lines.utf8).write(to: Self.linesURL)
    }
}
