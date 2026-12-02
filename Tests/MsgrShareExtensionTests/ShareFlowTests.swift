import Foundation
import MsgrSecurity
@testable import MsgrShareExtension
import MsgrStorage
import XCTest

/// MSGR-28.4-IOS: the share extension's behaviour (`ShareFlow`, the testable core behind `ShareExtensionCore`). Every
/// provider kind goes through the ONE outbox; an explicit Cancel and a system abort are pinned SEPARATELY — Cancel
/// touches nothing, an abort mid-image deletes the file it sealed — so one can never mask the other.
final class ShareFlowTests: XCTestCase {
    private var fixture: ShareExtensionFixture?

    override func setUpWithError() throws {
        fixture = try ShareExtensionFixture()
    }

    override func tearDownWithError() throws {
        fixture?.remove()
    }

    func testEveryProviderKindIsWrittenThroughTheOneOutbox() async throws {
        let fixture = try XCTUnwrap(fixture)
        let flow = try ShareFlow(outbox: fixture.parts.outbox, providers: [
            ShareExtensionFixture.textProvider("a note"),
            ShareExtensionFixture.urlProvider(XCTUnwrap(URL(string: "https://example.org/x"))),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        let outcome = await flow.send(to: ShareExtensionFixture.conversationID)

        XCTAssertEqual(outcome, .sent)
        let pending = try fixture.shares.pending()
        XCTAssertEqual(pending.map(\.conversationID), Array(repeating: ShareExtensionFixture.conversationID, count: 3))
        XCTAssertEqual(pending.map(Self.kind), ["text", "url", "image"])
        XCTAssertEqual(fixture.sealedFiles().count, 1)
    }

    /// Explicit Cancel: nothing is read, sealed or written — not even after a late send.
    func testCancelWritesNothing() async throws {
        let fixture = try XCTUnwrap(fixture)
        let flow = ShareFlow(outbox: fixture.parts.outbox, providers: [
            ShareExtensionFixture.textProvider("never stored"),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        XCTAssertEqual(flow.cancel(), .cancelled)
        let late = await flow.send(to: ShareExtensionFixture.conversationID)

        XCTAssertEqual(late, .cancelled)
        XCTAssertEqual(try fixture.shares.pending(), [])
        XCTAssertEqual(fixture.sealedFiles(), [])
    }

    /// A system abort (memory warning / expiry) landing while the image is being handed over: the file sealed for it
    /// is deleted and no row is written — the text loaded before it is not written either.
    func testAnAbortMidImageDeletesTheSealedFileAndWritesNothing() async throws {
        let fixture = try XCTUnwrap(fixture)
        let box = FlowBox()
        let flow = ShareFlow(outbox: fixture.parts.outbox, providers: [
            ShareExtensionFixture.textProvider("loaded first"),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL) { box.flow?.abort() },
        ])
        box.flow = flow

        let outcome = await flow.send(to: ShareExtensionFixture.conversationID)

        XCTAssertEqual(outcome, .aborted)
        XCTAssertEqual(try fixture.shares.pending(), [])
        XCTAssertEqual(fixture.sealedFiles(), [], "the partially handed-over image's sealed file survived the abort")
    }

    /// The outbox itself: a share stopped once its image is SEALED deletes that file (the abort's last window before
    /// the row would be written).
    func testAStopAfterSealingDeletesTheSealedFile() throws {
        let fixture = try XCTUnwrap(fixture)
        let outbox = fixture.parts.outbox

        XCTAssertThrowsError(try outbox.stage(
            imageAt: ShareExtensionFixture.photoURL, contentType: "image/jpeg",
            isCancelled: { !fixture.sealedFiles().isEmpty }
        )) { error in
            XCTAssertEqual(error as? ShareOutboxError, .cancelled)
        }
        XCTAssertEqual(fixture.sealedFiles(), [])
    }

    func testAConversationDeletedMeanwhileWritesNothingAndDeletesTheSealedFile() async throws {
        let fixture = try XCTUnwrap(fixture)
        let flow = ShareFlow(outbox: fixture.parts.outbox, providers: [
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        let outcome = await flow.send(to: "gone")

        XCTAssertEqual(outcome, .failed(.conversationNotFound))
        XCTAssertEqual(try fixture.shares.pending(), [])
        XCTAssertEqual(fixture.sealedFiles(), [])
    }

    func testUnsupportedOrBlankContentIsNothingToShare() async throws {
        let fixture = try XCTUnwrap(fixture)
        let flow = try ShareFlow(outbox: fixture.parts.outbox, providers: [
            ShareExtensionFixture.textProvider("   \n "),
            ShareExtensionFixture.urlProvider(XCTUnwrap(URL(string: "file:///etc/hosts"))),
        ])

        let outcome = await flow.send(to: ShareExtensionFixture.conversationID)

        XCTAssertEqual(outcome, .failed(.nothingToShare))
        XCTAssertEqual(try fixture.shares.pending(), [])
    }

    func testASecondSendAnswersTheFirstOutcomeAndWritesOnce() async throws {
        let fixture = try XCTUnwrap(fixture)
        let flow = ShareFlow(outbox: fixture.parts.outbox, providers: [ShareExtensionFixture.textProvider("once")])

        let first = await flow.send(to: ShareExtensionFixture.conversationID)
        let second = await flow.send(to: ShareExtensionFixture.conversationID)

        XCTAssertEqual([first, second], [.sent, .sent])
        XCTAssertEqual(try fixture.shares.pending().count, 1)
    }

    func testTheExtensionNeverCreatesAStore() throws {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("MsgrShareExtensionTests-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }

        XCTAssertThrowsError(
            try ShareExtensionEnvironment(containerRoot: { empty }, keychain: InMemoryKeychain()).open()
        ) { error in
            XCTAssertEqual(error as? MsgrStorageError, .databaseMissing)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: empty.path), [])
    }

    private static func kind(_ share: PendingShare) -> String {
        switch share.content {
        case .text: "text"
        case .url: "url"
        case .image: "image"
        }
    }
}
