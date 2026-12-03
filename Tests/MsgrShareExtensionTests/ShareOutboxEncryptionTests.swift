import Foundation
import MsgrProtocol
@testable import MsgrShareExtension
import MsgrStorage
import XCTest

/// MSGR-28.4-IOS AC2: content shared through the extension is persisted ONLY through the encrypted stores — the
/// SQLCipher database's `pending_shares` rows and the sealed attachment store — and no plaintext copy of it is written
/// anywhere in the App Group container. Drives the PRODUCTION hand-off (`ShareFlow` → `SharedItemLoader` →
/// `ShareOutbox`) with real `NSItemProvider`s, then reads every byte the container holds.
final class ShareOutboxEncryptionTests: XCTestCase {
    private var fixture: ShareExtensionFixture?

    override func setUpWithError() throws {
        fixture = try ShareExtensionFixture()
    }

    override func tearDownWithError() throws {
        fixture?.remove()
    }

    private static let sharedText = "Meet at the north gate at 18:40, bring the blue folder"
    private static let sharedLink = "https://example.org/msgr-28-4-shared-link?token=plaintext-marker"

    func testSharedTextLinkAndPhotoLeaveNoPlaintextAnywhereInTheContainer() async throws {
        let fixture = try XCTUnwrap(fixture)
        let photo = try Data(contentsOf: ShareExtensionFixture.photoURL)
        let flow = try ShareFlow(outbox: fixture.parts.outbox, providers: [
            ShareExtensionFixture.textProvider(Self.sharedText),
            ShareExtensionFixture.urlProvider(XCTUnwrap(URL(string: Self.sharedLink))),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        let outcome = await flow.send(to: ShareExtensionFixture.conversationID)

        XCTAssertEqual(outcome, .sent)
        let findings = try Self.plaintextFindings(in: fixture.root, needles: Self.needles(photo: photo))
        XCTAssertEqual(findings, [], "plaintext of the shared content was written outside the encrypted stores")
        // The database file itself is SQLCipher ciphertext: no cleartext SQLite header.
        let header = try Data(contentsOf: SharedContainer.databaseURL(in: fixture.root)).prefix(16)
        XCTAssertNotEqual(header, Data("SQLite format 3\u{0}".utf8))
    }

    func testTheEncryptedStoresHoldTheSharedContentExactly() async throws {
        let fixture = try XCTUnwrap(fixture)
        let photo = try Data(contentsOf: ShareExtensionFixture.photoURL)
        let flow = try ShareFlow(outbox: fixture.parts.outbox, providers: [
            ShareExtensionFixture.textProvider(Self.sharedText),
            ShareExtensionFixture.urlProvider(XCTUnwrap(URL(string: Self.sharedLink))),
            ShareExtensionFixture.imageProvider(fileAt: ShareExtensionFixture.photoURL),
        ])

        let outcome = await flow.send(to: ShareExtensionFixture.conversationID)

        XCTAssertEqual(outcome, .sent)
        let pending = try fixture.shares.pending()
        XCTAssertEqual(pending.count, 3)
        XCTAssertEqual(pending.compactMap { share -> String? in
            if case let .text(text) = share.content {
                return text
            }
            if case let .url(url) = share.content {
                return url
            }
            return nil
        }, [Self.sharedText, Self.sharedLink])
        let image = try XCTUnwrap(pending.last)
        guard case let .image(file, type, count) = image.content else { return XCTFail("no image row: \(image)") }
        XCTAssertEqual(type, "image/jpeg")
        XCTAssertEqual(count, Int64(photo.count))
        // The one sealed file opens under the key held only in the row, back to the shared bytes.
        XCTAssertEqual(try fixture.attachmentStore.read(file), photo)
        let sealed = try XCTUnwrap(fixture.sealedFiles().first)
        XCTAssertEqual(fixture.sealedFiles().map(\.lastPathComponent), [file.fileID])
        XCTAssertEqual(fixture.protections.protection(of: sealed), .complete)
        XCTAssertEqual(try sealed.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // No key material beside the file: the store directory holds only the sealed file.
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.attachmentsRoot.path)
        XCTAssertEqual(names, [file.fileID])
    }

    /// The scanner has teeth: a plaintext copy planted in the container is found (red against a hand-off that wrote
    /// one), so the empty findings above mean something.
    func testThePlaintextScannerFindsAPlantedCopy() throws {
        let fixture = try XCTUnwrap(fixture)
        let photo = try Data(contentsOf: ShareExtensionFixture.photoURL)
        let planted = fixture.root.appendingPathComponent("attachments/tmp/leak.txt", isDirectory: false)
        try FileManager.default.createDirectory(
            at: planted.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(Self.sharedText.utf8).write(to: planted)
        let photoCopy = fixture.root.appendingPathComponent("copy.jpg", isDirectory: false)
        try photo.write(to: photoCopy)

        let findings = try Self.plaintextFindings(in: fixture.root, needles: Self.needles(photo: photo))

        XCTAssertEqual(Set(findings), ["attachments/tmp/leak.txt: text", "copy.jpg: photo"])
    }

    // MARK: Scanner

    /// The byte strings that must never appear in the clear: the text, the link, and a window from the photo's
    /// entropy-coded middle (its EXIF header is shared by many JPEGs, its scan data by none).
    private static func needles(photo: Data) -> [(String, Data)] {
        let middle = photo.count / 2
        return [
            ("text", Data(sharedText.utf8)),
            ("link", Data(sharedLink.utf8)),
            ("link-marker", Data("plaintext-marker".utf8)),
            ("photo", photo.subdata(in: middle ..< min(photo.count, middle + 64))),
        ]
    }

    /// Every "relative path: needle" pair where a regular file under `root` contains a needle's bytes. Shared with
    /// MSGR-28.1-IOS's `DirectShareEncryptionTests`.
    static func plaintextFindings(in root: URL, needles: [(String, Data)]) throws -> [String] {
        let base = root.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        else { return ["unreadable container"] }
        var findings: [String] = []
        for case let url as URL in walker {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let bytes = try Data(contentsOf: url)
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
            for (name, needle) in needles where bytes.range(of: needle) != nil {
                findings.append("\(relative): \(name)")
            }
        }
        return findings
    }
}
