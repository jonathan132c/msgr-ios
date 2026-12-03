import Foundation
import MsgrProtocol
@testable import MsgrShareExtension
import MsgrStorage
import XCTest

/// MSGR-28.1-IOS AC2: content shared through a direct-share suggestion takes the picker's own hand-off — the suggestion
/// resolves (`ShareIntentResolution`) and the PRODUCTION `ShareFlow` → `SharedItemLoader` → `ShareOutbox` writes it —
/// so it is persisted ONLY in the encrypted stores (`pending_shares` rows in the SQLCipher database, the sealed
/// attachment store) and no plaintext copy of it lands anywhere in the App Group container. A suggestion that does not
/// resolve, and a refused share, write nothing at all.
final class DirectShareEncryptionTests: XCTestCase {
    private var fixture: ShareExtensionFixture?

    override func setUpWithError() throws {
        fixture = try ShareExtensionFixture()
    }

    override func tearDownWithError() throws {
        fixture?.remove()
    }

    private static let sharedText = "Direct share: the spare key is under the third flowerpot"
    private static let sharedLink = "https://example.org/msgr-28-1-direct-share?token=direct-plaintext-marker"

    /// Resolves the suggestion as the principal class does and, when it goes direct, runs the picker's hand-off.
    private func shareDirectly(identifier: String, providers: [NSItemProvider]) async throws -> ShareOutcome? {
        let parts = try XCTUnwrap(fixture).parts
        let opener = ShareStoreOpener(open: { parts })
        guard case let .direct(conversationID) = ShareIntentResolution.route(identifier: identifier, opener: opener),
              let opened = opener.opened
        else { return nil }
        return await ShareFlow(outbox: opened.outbox, providers: providers).send(to: conversationID)
    }

    func testADirectShareLeavesNoPlaintextAnywhereInTheContainer() async throws {
        let fixture = try XCTUnwrap(fixture)
        let photo = try Data(contentsOf: ShareExtensionFixture.photoURL)

        let outcome = try await shareDirectly(identifier: ShareExtensionFixture.conversationID, providers: [
            ShareExtensionFixture.textProvider(Self.sharedText),
            ShareExtensionFixture.urlProvider(XCTUnwrap(URL(string: Self.sharedLink))),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        XCTAssertEqual(outcome, .sent)
        let findings = try ShareOutboxEncryptionTests.plaintextFindings(
            in: fixture.root, needles: Self.needles(photo: photo)
        )
        XCTAssertEqual(findings, [], "plaintext of the direct share was written outside the encrypted stores")
        let header = try Data(contentsOf: SharedContainer.databaseURL(in: fixture.root)).prefix(16)
        XCTAssertNotEqual(header, Data("SQLite format 3\u{0}".utf8))
    }

    func testADirectShareWritesOnlyThePendingRowsAndTheOneSealedFile() async throws {
        let fixture = try XCTUnwrap(fixture)
        let photo = try Data(contentsOf: ShareExtensionFixture.photoURL)

        let outcome = try await shareDirectly(identifier: ShareExtensionFixture.conversationID, providers: [
            ShareExtensionFixture.textProvider(Self.sharedText),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        XCTAssertEqual(outcome, .sent)
        let pending = try fixture.shares.pending()
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(Set(pending.map(\.conversationID)), [ShareExtensionFixture.conversationID])
        guard case let .text(text) = pending.first?.content else { return XCTFail("no text row: \(pending)") }
        XCTAssertEqual(text, Self.sharedText)
        guard case let .image(file, _, _) = pending.last?.content else { return XCTFail("no image row: \(pending)") }
        XCTAssertEqual(try fixture.attachmentStore.read(file), photo)
        let sealed = try XCTUnwrap(fixture.sealedFiles().first)
        XCTAssertEqual(fixture.sealedFiles().map(\.lastPathComponent), [file.fileID])
        XCTAssertEqual(fixture.protections.protection(of: sealed), .complete)
        // Every file in the container is the database (and its SQLite sidecars) or that one sealed file.
        let written = try Self.writtenFiles(in: fixture.root).subtracting(Self.databaseFiles)
        XCTAssertEqual(written, ["attachments/\(file.fileID)"])
    }

    func testASuggestionThatDoesNotResolveWritesNothing() async throws {
        let fixture = try XCTUnwrap(fixture)
        let before = try Self.writtenFiles(in: fixture.root)

        let outcome = try await shareDirectly(identifier: "gone-conversation", providers: [
            ShareExtensionFixture.textProvider(Self.sharedText),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        XCTAssertNil(outcome, "an unresolved suggestion falls back to the picker")
        XCTAssertEqual(try fixture.shares.pending(), [])
        XCTAssertEqual(fixture.sealedFiles(), [])
        XCTAssertEqual(try Self.writtenFiles(in: fixture.root), before)
    }

    func testARefusedDirectShareWritesNothing() async throws {
        let fixture = try XCTUnwrap(fixture)
        // Nothing msgr can share (blank text, a non-web link): refused before any write.
        let outcome = try await shareDirectly(identifier: ShareExtensionFixture.conversationID, providers: [
            ShareExtensionFixture.textProvider("   \n "),
            ShareExtensionFixture.urlProvider(XCTUnwrap(URL(string: "file:///etc/hosts"))),
        ])

        XCTAssertEqual(outcome, .failed(.nothingToShare))
        XCTAssertEqual(try fixture.shares.pending(), [])
        XCTAssertEqual(fixture.sealedFiles(), [])
    }

    // MARK: Helpers

    private static func needles(photo: Data) -> [(String, Data)] {
        let middle = photo.count / 2
        return [
            ("text", Data(sharedText.utf8)),
            ("link", Data(sharedLink.utf8)),
            ("link-marker", Data("direct-plaintext-marker".utf8)),
            ("photo", photo.subdata(in: middle ..< min(photo.count, middle + 64))),
        ]
    }

    private static let databaseFiles: Set<String> = {
        let name = SharedContainer.databaseURL(in: URL(fileURLWithPath: "/")).lastPathComponent
        return [name, "\(name)-wal", "\(name)-shm", "\(name)-journal"]
    }()

    /// Every regular file under `root`, relative to it.
    private static func writtenFiles(in root: URL) throws -> Set<String> {
        let base = root.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        else { return ["unreadable container"] }
        var files: Set<String> = []
        for case let url as URL in walker {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            files.insert(String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1)))
        }
        return files
    }
}
