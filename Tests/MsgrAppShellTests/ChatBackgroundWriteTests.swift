import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrAppShell
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import UniformTypeIdentifiers
import XCTest

/// MSGR-29.2-IOS: the one write behind `ConversationMessaging.setChatBackground` (shared by the live and the DEBUG
/// UI-test messaging) never stores the picked file as picked: the photo is re-encoded without GPS / EXIF / TIFF and
/// downscaled before it reaches the encrypted store; bytes that are no image are refused with nothing written; nil
/// restores the default background.
final class ChatBackgroundWriteTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private static var gpsFixture: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg")
    }

    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatBackgroundWriteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
    }

    override func tearDownWithError() throws {
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> (MessageStore, String) {
        let database = try XCTUnwrap(database)
        let id = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.peer)
        return (MessageStore(database: database), id)
    }

    private static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @MainActor
    func testAPickedPhotoIsStoredWithoutItsMetadata() async throws {
        let original = try Data(contentsOf: Self.gpsFixture)
        let before = try Self.properties(original)
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the fixture must carry GPS, or this passes vacuously")
        let (messages, id) = try store()

        // The picker may unlink its URL as soon as the transfer callback returns.
        let pickerURL = try writePhoto(original)
        let photo = try ChatBackgroundFile(opening: pickerURL)
        defer { withExtendedLifetime(photo) {} }
        try FileManager.default.removeItem(at: pickerURL)
        try await ChatBackgroundWrite.store(photo.url, conversationID: id, messages: messages)

        let stored = try XCTUnwrap(messages.chatBackground(conversationID: id), "nothing was stored")
        XCTAssertNotEqual(stored, original, "the picked file was stored as picked")
        let after = try Self.properties(stored)
        XCTAssertNil(after[kCGImagePropertyGPSDictionary], "the stored background kept its GPS")
        XCTAssertNil(after[kCGImagePropertyExifDictionary], "the stored background kept its EXIF")
        XCTAssertNil(after[kCGImagePropertyTIFFDictionary], "the stored background kept its TIFF")
        XCTAssertEqual(try messages.snapshot(conversationID: id).chatBackground, stored)
    }

    @MainActor
    func testALargePhotoIsDownscaledToTheStoredEdge() async throws {
        let (messages, id) = try store()

        let url = try writePhoto(Self.jpeg(width: 3200, height: 200))
        try await ChatBackgroundWrite.store(url, conversationID: id, messages: messages)

        let properties = try Self.properties(XCTUnwrap(messages.chatBackground(conversationID: id)))
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, ChatBackgroundWrite.maxPixel)
    }

    @MainActor
    func testBytesThatAreNoImageAreRefusedAndWriteNothing() async throws {
        let (messages, id) = try store()

        do {
            try await ChatBackgroundWrite.store(
                writePhoto(Data("not a photo".utf8)),
                conversationID: id,
                messages: messages
            )
            XCTFail("an invalid photo was accepted")
        } catch {
            XCTAssertNil(try messages.chatBackground(conversationID: id))
        }
    }

    @MainActor
    func testNilRestoresTheDefaultBackground() async throws {
        let (messages, id) = try store()
        let url = try writePhoto(Self.jpeg(width: 40, height: 30))
        try await ChatBackgroundWrite.store(url, conversationID: id, messages: messages)

        try await ChatBackgroundWrite.store(nil, conversationID: id, messages: messages)

        XCTAssertNil(try messages.chatBackground(conversationID: id))
    }

    /// MSGR-11.202-IOS: a removal needs only the database write, so a photo still encoding (here: the encode queue
    /// held by the test until the removal is observed) must not delay it.
    @MainActor
    func testARemovalDoesNotWaitOnThePhotoEncodeQueue() async throws {
        let (messages, id) = try store()
        try messages.setChatBackground(Self.jpeg(width: 40, height: 30), conversationID: id)
        let encoding = DispatchSemaphore(value: 0)
        ChatBackgroundWrite.encodeQueue.async { encoding.wait() }
        defer { encoding.signal() }

        let removed = expectation(description: "the removal finishes while a photo encode holds the queue")
        Task { @MainActor in
            try await ChatBackgroundWrite.store(nil, conversationID: id, messages: messages)
            removed.fulfill()
        }
        await fulfillment(of: [removed], timeout: 5)

        XCTAssertNil(try messages.chatBackground(conversationID: id))
    }

    private func writePhoto(_ data: Data) throws -> URL {
        let url = try XCTUnwrap(directory).appendingPathComponent("import")
        try data.write(to: url)
        return url
    }

    /// A flat-colour JPEG of the given size, generated so no binary ships.
    private static func jpeg(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
