@testable import MsgrStoriesFeature
import XCTest

/// MSGR-11.178-IOS: the picked video's temporary copy — protected at creation, before any byte of the plaintext is
/// written, and never left behind by a failed step. macOS has no file-protection classes, so the protection is pinned
/// as the attributes handed to the create call (`.complete` on iOS), not as the kernel's effect.
final class StoryProtectedTempCopyTests: XCTestCase {
    private enum Injected: Error {
        case writeFailed
    }

    private var directory: URL?

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("protected-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directory = url
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A source just over two chunks, so the copy streams more than one step.
    private func source() throws -> (URL, Data) {
        let url = try XCTUnwrap(directory).appendingPathComponent("picked.mov", isDirectory: false)
        let bytes = Data((0 ..< (StoryProtectedTempCopy.chunkSize * 2 + 17)).map { UInt8($0 % 251) })
        try bytes.write(to: url)
        return (url, bytes)
    }

    private func destination() throws -> URL {
        try XCTUnwrap(directory).appendingPathComponent("copy.mov", isDirectory: false)
    }

    func testTheCopyHoldsTheSourceBytes() throws {
        let (source, bytes) = try source()
        let destination = try destination()

        try StoryProtectedTempCopy.copy(source, to: destination)

        XCTAssertEqual(try Data(contentsOf: destination), bytes)
    }

    func testProtectionIsGivenAtCreationBeforeAnyByteIsWritten() throws {
        let (source, _) = try source()
        let destination = try destination()
        var events: [String] = []
        var given: [FileAttributeKey: Any]?

        try StoryProtectedTempCopy.copy(
            source,
            to: destination,
            create: { path, attributes in
                events.append("create")
                given = attributes
                return FileManager.default.createFile(atPath: path, contents: nil, attributes: attributes)
            },
            write: { chunk, handle in
                events.append("write")
                try handle.write(contentsOf: chunk)
            }
        )

        XCTAssertEqual(events.first, "create", "bytes were written before the protected file was created")
        XCTAssertEqual(events.filter { $0 == "create" }.count, 1)
        XCTAssertEqual(events.filter { $0 == "write" }.count, 3, "the source is streamed in chunks")
        XCTAssertEqual(
            given?[.protectionKey] as? FileProtectionType,
            StoryProtectedTempCopy.attributes?[.protectionKey] as? FileProtectionType
        )
        #if os(iOS)
            XCTAssertEqual(given?[.protectionKey] as? FileProtectionType, .complete)
        #endif
    }

    func testAFailedWriteLeavesNoCopyBehind() throws {
        let (source, _) = try source()
        let destination = try destination()

        XCTAssertThrowsError(
            try StoryProtectedTempCopy.copy(source, to: destination, write: { _, _ in throw Injected.writeFailed })
        ) { error in
            XCTAssertEqual(error as? Injected, .writeFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "a failed copy was left in tmp/")
    }

    func testAFailedCreateLeavesNoCopyBehind() throws {
        let (source, _) = try source()
        let destination = try destination()

        XCTAssertThrowsError(try StoryProtectedTempCopy.copy(source, to: destination, create: { _, _ in false }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testAnUnreadableSourceLeavesNoCopyBehind() throws {
        let missing = try XCTUnwrap(directory).appendingPathComponent("gone.mov", isDirectory: false)
        let destination = try destination()

        XCTAssertThrowsError(try StoryProtectedTempCopy.copy(missing, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "an empty copy was left in tmp/")
    }
}
