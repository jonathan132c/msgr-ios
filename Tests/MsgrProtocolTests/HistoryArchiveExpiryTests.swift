import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-7.6-IOS, docs/history-transfer.md Expiry: the receiving side (`HistoryArchiveReader`, what MSGR-12.8-DESKTOP
/// implements) refuses a decision at or after its `expiresAt` before it decrypts anything; one millisecond earlier
/// the same archive, produced by the phone's real export, still opens.
final class HistoryArchiveExpiryTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnExpiredDecisionIsRefusedBeforeAnythingIsDecrypted() async throws {
        let phone = try HistoryPhone(directory: XCTUnwrap(directory))
        try phone.text("hello", at: HistoryPhone.linkStart - 1000)
        try await phone.transfer().transfer(phone.session(), to: phone.newDevice.publicKey.serialize())
        let archive = try XCTUnwrap(phone.receivedDecision().archive)
        XCTAssertEqual(archive.expiresAt, HistoryTransferRules.expiresAt(createdAt: HistoryPhone.linkStart))
        let indexBytes = try XCTUnwrap(phone.relay.object(archive.indexAttachmentId))

        XCTAssertNoThrow(
            try HistoryArchiveReader.index(indexBytes, archive: archive, now: archive.expiresAt - 1),
            "the last millisecond before expiry still opens"
        )
        for late in [archive.expiresAt, archive.expiresAt + 86_400_000] {
            XCTAssertThrowsError(try HistoryArchiveReader.index(indexBytes, archive: archive, now: late)) { error in
                XCTAssertEqual(error as? HistoryArchiveReadError, .expired, "an expired decision opens nothing")
            }
        }
        var damaged = indexBytes
        damaged[damaged.startIndex] ^= 0x01
        XCTAssertThrowsError(
            try HistoryArchiveReader.index(damaged, archive: archive, now: archive.expiresAt)
        ) { error in
            XCTAssertEqual(error as? HistoryArchiveReadError, .expired, "expiry is checked before the digest")
        }
    }
}
