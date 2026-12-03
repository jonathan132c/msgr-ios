import CoreGraphics
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import Observation
import UniformTypeIdentifiers
import XCTest

/// MSGR-29.3-IOS AC1: a picked photo, taken through the WHOLE background-change flow — the production
/// `ChatBackgroundFile` Transferable import (the `FileRepresentation` PhotosPicker's `loadTransferable` runs, here via
/// `NSItemProvider.loadTransferable`), the conversation model's `loadChatBackground`, the live messaging witness and
/// `ChatBackgroundWrite` into the encrypted store — is stored as THAT picture: the persisted `chat_background` photo
/// decodes to the selection's size and pixels, a second, different pick replaces it the same way, and no failure line
/// shows. Every wait is on the effect's own signal (the flow's task, the model's observation), bounded.
@MainActor
final class ChatBackgroundPickFlowTests: XCTestCase {
    private struct RGB: Equatable {
        let red: Int, green: Int, blue: Int
    }

    /// A picture split vertically into two flat colours.
    private struct Picture {
        let width: Int, height: Int, left: RGB, right: RGB
    }

    private static let red = RGB(red: 230, green: 30, blue: 40)
    private static let blue = RGB(red: 20, green: 60, blue: 220)
    // Red left / blue right, landscape; then the swap, portrait — a store keeping any other image fails both.
    private static let firstPick = Picture(width: 240, height: 120, left: red, right: blue)
    private static let secondPick = Picture(width: 90, height: 180, left: blue, right: red)

    func testAPickedPhotoThroughTheImportIsStoredAsTheSelectedPicture() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PickFlow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        defer { try? database.close() }
        let messages = MessageStore(database: database)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database), messages: messages, calendar: calendar
        )
        let id = ConversationFixture.conversationID
        let model = try makeModel(database: database, keychain: keychain, root: root, calendar: calendar)
        model.start()
        defer { model.stop() }

        try await pick(Self.jpeg(Self.firstPick), into: model, root: root)
        let first = try XCTUnwrap(messages.chatBackground(conversationID: id), "the pick stored nothing")
        try Self.assert(first, matches: Self.firstPick, "the first pick")
        await observed("the model draws the stored first pick") { model.chatBackground == first }
        XCTAssertFalse(model.chatBackgroundFailed, "a valid pick showed the failure line")

        try await pick(Self.jpeg(Self.secondPick), into: model, root: root)
        let second = try XCTUnwrap(messages.chatBackground(conversationID: id), "the second pick stored nothing")
        try Self.assert(second, matches: Self.secondPick, "the second pick")
        await observed("the model draws the stored second pick") { model.chatBackground == second }
        XCTAssertFalse(model.chatBackgroundFailed, "a valid second pick showed the failure line")
    }

    /// Hands `photo` to the flow exactly as `ChatBackgroundFlow` does with a picker item: the model's
    /// `loadChatBackground`, whose load is the Transferable import of a provider-owned file the provider unlinks as
    /// soon as the import returns. Waits for the flow's own task.
    private func pick(_ photo: Data, into model: ConversationModel, root: URL) async throws {
        let picked = root.appendingPathComponent("picked-\(UUID().uuidString).jpg")
        try photo.write(to: picked)
        let provider = try XCTUnwrap(NSItemProvider(contentsOf: picked), "no item provider for the picked file")
        let flow = model.loadChatBackground {
            defer { try? FileManager.default.removeItem(at: picked) }
            return try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadTransferable(type: ChatBackgroundFile.self) { continuation.resume(with: $0) }
            }
        }
        await flow.value
    }

    private func makeModel(
        database: MsgrDatabase,
        keychain: InMemoryKeychain,
        root: URL,
        calendar: Calendar
    ) throws -> ConversationModel {
        let launch = LaunchDatabase { database }
        let session = URLSession(configuration: .ephemeral)
        addTeardownBlock { session.invalidateAndCancel() }
        let store = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
        let baseURL = try XCTUnwrap(URL(string: "https://msgr.invalid"))
        let live = LiveConversationMessaging(
            database: launch, keychain: keychain, baseURL: baseURL,
            credential: DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "test-password"),
            preferences: { .defaults }, linkMetadata: LinkPreviewFetcher(), sounds: { nil },
            donations: nil, transport: URLSessionAttachmentTransport(session: session),
            attachmentStore: store, downloadClaims: AttachmentDownloadClaims(now: { Date(timeIntervalSince1970: 1) }),
            session: session
        )
        return ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { MessageStore(database: database) },
            messaging: live,
            attachments: LocalConversationAttachmentAccess(database: launch, store: store),
            calendar: calendar
        )
    }

    private func observed(_ description: String, _ predicate: @escaping @MainActor () -> Bool) async {
        let signal = expectation(description: description)
        let observer = PickFlowObservation(predicate: predicate, signal: signal)
        observer.arm()
        await fulfillment(of: [signal], timeout: 5)
    }

    // MARK: - Pictures

    /// The stored bytes decode to the picture's size with its left colour in the left half and its right colour in
    /// the right half (sampled at each half's centre, JPEG-tolerant).
    private static func assert(_ data: Data, matches picture: Picture, _ context: String) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil), "\(context): not an image")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), "\(context): does not decode")
        XCTAssertEqual(image.width, picture.width, "\(context): the stored width is not the selection's")
        XCTAssertEqual(image.height, picture.height, "\(context): the stored height is not the selection's")
        let pixels = try rgba(image)
        let middle = image.height / 2
        assertClose(pixel(pixels, image, x: image.width / 4, y: middle), picture.left, "\(context): left half")
        assertClose(pixel(pixels, image, x: image.width * 3 / 4, y: middle), picture.right, "\(context): right half")
    }

    private static func assertClose(_ actual: RGB, _ expected: RGB, _ context: String) {
        let distance = max(
            abs(actual.red - expected.red),
            abs(actual.green - expected.green),
            abs(actual.blue - expected.blue)
        )
        XCTAssertLessThanOrEqual(distance, 24, "\(context): stored \(actual), selected \(expected)")
    }

    private static func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        XCTAssertTrue(drawn, "could not read the stored pixels")
        return bytes
    }

    private static func pixel(_ bytes: [UInt8], _ image: CGImage, x: Int, y: Int) -> RGB {
        let offset = (y * image.width + x) * 4
        return RGB(red: Int(bytes[offset]), green: Int(bytes[offset + 1]), blue: Int(bytes[offset + 2]))
    }

    /// The picture as a JPEG, generated so no binary ships.
    private static func jpeg(_ picture: Picture) throws -> Data {
        let (width, height) = (picture.width, picture.height)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for (color, originX) in [(picture.left, 0), (picture.right, width / 2)] {
            context.setFillColor(
                red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255,
                alpha: 1
            )
            context.fill(CGRect(x: originX, y: 0, width: width / 2, height: height))
        }
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
        ))
        let options = [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}

@MainActor
private final class PickFlowObservation {
    let predicate: @MainActor () -> Bool
    let signal: XCTestExpectation
    private var done = false

    init(predicate: @escaping @MainActor () -> Bool, signal: XCTestExpectation) {
        self.predicate = predicate
        self.signal = signal
    }

    func arm() {
        guard !done else { return }
        let satisfied = withObservationTracking { predicate() } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        if satisfied {
            done = true
            signal.fulfill()
        }
    }
}
