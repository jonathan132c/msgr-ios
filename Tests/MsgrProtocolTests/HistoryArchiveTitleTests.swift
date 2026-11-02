import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-2.12-IOS: a direct conversation titled only by the address-book name of the contact the user picked is carried
/// in the MSGR-7.6-IOS history archive with no title, so that name is nowhere in the manifest the linked device
/// decrypts nor at the relay — over the REAL encrypted stores, the production archiver and the production reader.
final class HistoryArchiveTitleTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnAddressBookOnlyTitleNeverReachesTheManifest() async throws {
        let phone = try HistoryPhone(directory: XCTUnwrap(directory))
        let contactName = "Address-book-\(UUID().uuidString)"
        let peer = "00000000-0000-4000-8000-000000000003"
        try phone.conversations.insertConversation(
            NewConversation(id: "c2", kind: .direct, title: contactName, recipientAci: peer)
        )
        try phone.messages.write { db in
            try db.execute(
                sql: "INSERT INTO peer_profiles (aci, contact_name) VALUES (?, ?)",
                arguments: [peer, contactName]
            )
        }
        try phone.text("one", at: HistoryPhone.linkStart - 1000)

        try await phone.transfer().transfer(phone.session(), to: phone.newDevice.publicKey.serialize())

        let manifest = try phone.imported().manifest
        XCTAssertEqual(manifest.conversations.map(\.id), ["c1", "c2"])
        let titles = Dictionary(uniqueKeysWithValues: manifest.conversations.map { ($0.id, $0.title) })
        XCTAssertEqual(titles["c2"], .some(nil), "the contact name left the phone")
        XCTAssertEqual(titles["c1"], "Ana", "a title with no peer profile row is kept")
        let archive = try XCTUnwrap(phone.receivedDecision().archive)
        let index = try HistoryArchiveReader.index(
            XCTUnwrap(phone.relay.object(archive.indexAttachmentId)),
            archive: archive,
            now: HistoryPhone.linkStart
        )
        let manifestPart = try XCTUnwrap(index.parts.first { $0.index == 0 })
        let plaintext = try HistoryArchiveReader.open(
            part: XCTUnwrap(phone.relay.object(manifestPart.attachmentId)),
            index: manifestPart.index,
            digest: manifestPart.digest,
            archiveKey: archive.archiveKey
        )
        XCTAssertNil(plaintext.range(of: Data(contactName.utf8)), "no address-book name in the manifest bytes")
        for data in phone.relay.storedObjects.values {
            XCTAssertNil(data.range(of: Data(contactName.utf8)), "nor at the relay")
        }
    }
}
