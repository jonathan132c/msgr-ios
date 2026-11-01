import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// The relay's failure when it never reaches the new device.
private struct RelayOffline: Error {}

/// The decision relay that never reaches the new device.
private struct UnreachableDelivery: HistoryKeyDelivering {
    func deliver(_: ProvisioningEnvelopeBody) async throws {
        throw RelayOffline()
    }
}

/// MSGR-7.6-IOS, docs/history-transfer.md Retry / resume: once the session's one-time key is consumed no failure can be
/// resumed, so `HistoryTransfer` itself deletes the attempt's sealed parts; a failure before consumption keeps them
/// for the resume within the same session.
final class HistoryTransferCleanupTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAFailedDeliveryAfterTheKeyWasConsumedLeavesNoSealedParts() async throws {
        let phone = try HistoryPhone(directory: XCTUnwrap(directory))
        try phone.text("one", at: HistoryPhone.linkStart - 2000)
        try phone.media(Data(repeating: 0x5A, count: 4096), at: HistoryPhone.linkStart - 1000)
        let work = phone.workDirectory
        let transfer = HistoryTransfer(
            messages: phone.messages,
            attachments: phone.attachments,
            uploader: phone.relay,
            delivery: UnreachableDelivery(),
            isLinked: { _ in true },
            workDirectory: { work.appendingPathComponent($0, isDirectory: true) }
        )
        let session = phone.session()
        let parts = work.appendingPathComponent(session.archiveId, isDirectory: true)

        do throws(HistoryTransferFailure) {
            try await transfer.transfer(session, to: phone.newDevice.publicKey.serialize())
            XCTFail("an unreachable relay must fail the transfer")
        } catch {
            XCTAssertEqual(error, .deliveryFailed)
        }
        XCTAssertTrue(session.isConsumed, "the key was consumed when the decision was sealed")
        XCTAssertEqual(phone.relay.storedObjects.count, 3, "manifest, media and index went up first")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: parts.path),
            "a failure after the key was consumed cannot be resumed, so no sealed part stays on the phone"
        )

        do throws(HistoryTransferFailure) {
            try await transfer.transfer(session, to: phone.newDevice.publicKey.serialize())
            XCTFail("a retry under the consumed key must be refused")
        } catch {
            XCTAssertEqual(error, .keyConsumed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: parts.path), "the refused retry writes nothing")
    }

    func testAFailedUploadBeforeConsumptionKeepsThePartsForTheResume() async throws {
        let phone = try HistoryPhone(directory: XCTUnwrap(directory))
        try phone.text("one", at: HistoryPhone.linkStart - 2000)
        try phone.media(Data(repeating: 0x5A, count: 4096), at: HistoryPhone.linkStart - 1000)
        let session = phone.session()
        let parts = phone.workDirectory.appendingPathComponent(session.archiveId, isDirectory: true)
        phone.relay.fail(file: "1.part", times: HistoryTransferRules.maxUploadAttempts)

        do throws(HistoryTransferFailure) {
            try await phone.transfer().transfer(session, to: phone.newDevice.publicKey.serialize())
            XCTFail("the upload budget is spent")
        } catch {
            XCTAssertEqual(error, .uploadFailed)
        }
        XCTAssertFalse(session.isConsumed)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: HistoryArchiver.url(of: 1, in: parts).path),
            "the session can still resume, so its sealed parts stay"
        )
    }
}
