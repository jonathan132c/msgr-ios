import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-7.6-IOS: the recipient must still be linked when the one-time key leaves, not only when the export starts —
/// an unlink while the archive uploads leaves the device without a key (docs/history-transfer.md, Consent step 4).
final class HistoryTransferRecipientTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testADeviceUnlinkedDuringTheUploadGetsNoKey() async throws {
        let phone = try HistoryPhone(directory: XCTUnwrap(directory))
        try phone.text("one", at: HistoryPhone.linkStart - 2000)
        try phone.media(Data(repeating: 0x5A, count: 4096), at: HistoryPhone.linkStart - 1000)
        let relay = phone.relay
        let session = phone.session()
        // Linked when the transfer starts; unlinked by the owner once the first part has gone up.
        let transfer = phone.transfer { _ in relay.uploadAttempts == 0 }

        do throws(HistoryTransferFailure) {
            try await transfer.transfer(session, to: phone.newDevice.publicKey.serialize())
            XCTFail("a device unlinked during the transfer must get no key")
        } catch {
            XCTAssertEqual(error, .recipientUnavailable)
        }
        XCTAssertEqual(relay.storedObjects.count, 3, "manifest, media and index went up before the re-check")
        XCTAssertFalse(session.isConsumed, "the one-time key was never consumed")
        XCTAssertTrue(phone.delivery.bodies.isEmpty, "no decision and no key reach the unlinked device")
    }
}
