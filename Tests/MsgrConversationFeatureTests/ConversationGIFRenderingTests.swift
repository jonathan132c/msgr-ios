import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-5.15-IOS AC2 / AC3 through the conversation's real rendering path: a stored image/gif row in a real encrypted
/// temp database is presented as the animated GIF kind, its bytes (read through the `ConversationAttachmentAccess`
/// fake) decode to the animation, and MALFORMED bytes degrade the row to the generic file row instead of trapping.
/// A failed download stays "Couldn't open attachment" — the decode fallback and the download failure are distinct.
/// Every wait is on the model's own observed change, bounded.
@MainActor
final class ConversationGIFRenderingTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var model: ConversationModel?

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Started {
        let model: ConversationModel
        let stored: String
        let failed: String
    }

    private static func gif(_ state: AttachmentState) -> NewAttachment {
        NewAttachment(
            remoteID: UUID().uuidString.lowercased(),
            contentType: "image/gif",
            fileName: "party.gif",
            size: 2048,
            width: 1,
            height: 1,
            digest: Data(count: 32),
            localFile: state == .stored
                ? AttachmentLocalFile(fileID: UUID().uuidString, key: Data(count: 32), nonce: Data(count: 12))
                : nil,
            state: state
        )
    }

    /// The artboard conversation in a fresh encrypted temp database, plus one stored and one failed outgoing GIF.
    private func seededStore() throws -> (messages: MessageStore, ids: [String]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationGIFRenderingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let ids = try [AttachmentState.stored, .failed].enumerated().map { offset, state in
            try messages.insertOutgoingAttachment(
                conversationID: ConversationFixture.conversationID,
                body: nil,
                attachments: [Self.gif(state)],
                timestamp: now + Int64(offset)
            )
        }
        return (messages, ids)
    }

    /// A started model over `seededStore()` whose local access serves `bytes` for every image read.
    private func started(serving bytes: Data) async throws -> Started {
        let (messages, ids) = try seededStore()
        let stored = ids[0]
        let failed = ids[1]
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: RecordingMessaging(),
            attachments: FakeAttachmentAccess(photo: bytes),
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB")
        )
        self.model = model
        model.start()
        await waitUntil("both GIF rows load") {
            model.rows.contains { $0.id == stored } && model.rows.contains { $0.id == failed }
        }
        return Started(model: model, stored: stored, failed: failed)
    }

    private func gifRow(_ model: ConversationModel, _ id: String) throws -> AttachmentRowContent {
        try XCTUnwrap(model.rows.first { $0.id == id }?.attachments.first)
    }

    func testAStoredGIFRendersWithTheAnimatedComponent() async throws {
        let bytes = try Data(contentsOf: GIFFrameDecoderTests.animatedGIF)
        let seeded = try await started(serving: bytes)
        let (model, stored) = (seeded.model, seeded.stored)
        let row = try gifRow(model, stored)
        XCTAssertNotEqual(row.kind, .photo, "the GIF was given the static photo thumbnail")
        guard case .gif = row.kind else { return XCTFail("the GIF row is \(row.kind), not the animated kind") }

        let rendering = await model.gifRendering(messageID: stored, position: 0)
        guard case let .animated(animation) = rendering else {
            return XCTFail("a valid GIF did not reach the animated component: \(String(describing: rendering))")
        }
        XCTAssertEqual(animation.frames.count, 2)
    }

    func testMalformedGIFBytesFallBackToTheGenericFileRowWithoutCrashing() async throws {
        let malformed = [
            Data("GIF89a".utf8) + Data(repeating: 0xAB, count: 64),
            Data("definitely not a gif".utf8),
        ]
        for bytes in malformed {
            let seeded = try await started(serving: bytes)
            let (model, stored) = (seeded.model, seeded.stored)
            let row = try gifRow(model, stored)
            let rendering = await model.gifRendering(messageID: stored, position: 0)
            // Reaching this line at all is the no-crash evidence: the decode ran in this process.
            guard case let .fallback(fallback) = rendering else {
                return XCTFail("malformed bytes were not given the file fallback: \(String(describing: rendering))")
            }
            XCTAssertEqual(fallback.kind, .file(name: "party.gif", size: model.presenter.fileSize(2048)))
            XCTAssertEqual(fallback.position, row.position)
            model.stop()
        }
    }

    /// The row's task ending (scrolled away) cancels the decode: nothing is drawn, so the row decodes again when it
    /// reappears — a cancellation is never mistaken for a malformed GIF.
    func testACancelledRenderingYieldsNothingRatherThanTheFallback() async throws {
        let bytes = try Data(contentsOf: GIFFrameDecoderTests.animatedGIF)
        let seeded = try await started(serving: bytes)
        let (model, stored) = (seeded.model, seeded.stored)
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await model.gifRendering(messageID: stored, position: 0)
        }
        let rendering = await task.value
        XCTAssertNil(rendering, "a cancelled decode still produced \(String(describing: rendering))")
    }

    func testAFailedGIFDownloadStaysUnavailableNotTheDecodeFallback() async throws {
        let seeded = try await started(serving: Data())
        let (model, failed) = (seeded.model, seeded.failed)
        let row = try gifRow(model, failed)
        XCTAssertEqual(row.kind, .unavailable)
        XCTAssertEqual(row.label, ConversationPresenter.unavailableText)
        let rendering = await model.gifRendering(messageID: failed, position: 0)
        XCTAssertNil(rendering, "a failed download was routed through the GIF decoder")
    }

    func testOnlyAGIFRowIsDecoded() async throws {
        let model = try await started(serving: Data()).model
        let rendering = await model.gifRendering(messageID: ConversationFixture.questionID, position: 0)
        XCTAssertNil(rendering, "a text row was handed to the GIF decoder")
    }
}
