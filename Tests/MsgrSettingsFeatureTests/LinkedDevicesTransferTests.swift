import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-7.6-IOS: the post-link history decision. Only an explicit Transfer history or Start fresh for the device the
/// last link added reaches the `HistoryTransferring` seam — once; Cancel, a dismissed dialog, a missing decision, a
/// device that is gone and a second choice reach nothing.
@MainActor
final class LinkedDevicesTransferTests: XCTestCase {
    private static let newDeviceKey = Data([0x05] + Array(repeating: 0x7B, count: 32))

    private static func device(_ id: Int) -> LinkedDeviceInfo {
        LinkedDeviceInfo(
            id: id,
            name: "Device \(id)",
            linkedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastActive: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    /// A model that loads [1] and, after the link, sees [1, 2].
    private func makeModel(history: (any HistoryTransferring)?) -> LinkedDevicesModel {
        LinkedDevicesModel(
            listing: ScriptedListing([Self.device(1)], then: [[Self.device(1), Self.device(2)]]),
            linking: ScriptedLinking(),
            history: history,
            sleep: { _ in }
        )
    }

    private func link(_ model: LinkedDevicesModel) async {
        await model.load()
        model.scanned(LinkingQRPayload.text(address: "abc", publicKey: Self.newDeviceKey))
        await model.confirmLink()
    }

    func testALinkRaisesTheDecisionAndSendsNothingYet() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)

        await link(model)

        XCTAssertEqual(model.pendingHistoryDevice?.id, 2)
        XCTAssertEqual(model.notice, .linked(name: "Device 2"))
        XCTAssertEqual(history.calls, [], "missing consent: nothing is transferred")
    }

    func testTransferHistoryCallsTheSeamOnceForTheLinkedDevice() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)
        await link(model)

        await model.transferHistory()
        await model.transferHistory()

        XCTAssertEqual(history.calls, [.init(choice: .transfer, deviceId: 2)])
        XCTAssertEqual(model.notice, .historyTransferred)
        XCTAssertNil(model.pendingHistoryDevice)
        XCTAssertFalse(model.isTransferringHistory)
    }

    func testStartFreshIsAnExplicitNoTransferVerdict() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)
        await link(model)

        await model.startFresh()

        XCTAssertEqual(history.calls, [.init(choice: .startFresh, deviceId: 2)], "never a transfer")
        XCTAssertEqual(model.notice, .historyStartedFresh)
    }

    func testCancelSendsNothingAndAcceptsNoLaterChoice() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)
        await link(model)
        let device = Self.device(2)

        model.cancelHistoryTransfer()
        await model.decideHistory(.transfer, for: device)
        await model.transferHistory()

        XCTAssertEqual(history.calls, [])
        XCTAssertNil(model.pendingHistoryDevice)
    }

    func testTheDialogsOwnDismissalStillLetsItsButtonDecide() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)
        await link(model)
        let device = Self.device(2)

        model.dismissHistoryDecision()
        XCTAssertEqual(history.calls, [], "a dismissal alone sends nothing")
        await model.decideHistory(.transfer, for: device)

        XCTAssertEqual(history.calls, [.init(choice: .transfer, deviceId: 2)])
    }

    func testAChoiceForAnyOtherDeviceIsRefused() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)
        await link(model)

        await model.decideHistory(.transfer, for: Self.device(3))
        await model.decideHistory(.transfer, for: Self.device(1))

        XCTAssertEqual(history.calls, [], "only the device this link added")
        XCTAssertEqual(model.pendingHistoryDevice?.id, 2)
    }

    func testNoDecisionWithoutALink() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)
        await model.load()

        await model.decideHistory(.transfer, for: Self.device(2))
        await model.transferHistory()

        XCTAssertEqual(history.calls, [])
    }

    func testAnUnlinkedDeviceGetsNothing() async {
        let history = RecordingHistory()
        let model = makeModel(history: history)
        await link(model)

        await model.confirmUnlink(Self.device(2))
        await model.decideHistory(.transfer, for: Self.device(2))

        XCTAssertEqual(history.calls, [])
        XCTAssertNil(model.pendingHistoryDevice)
    }

    func testARevokedRecipientAndAFailureAreReportedAsNothingShared() async {
        let revoked = RecordingHistory(failure: .recipientUnavailable)
        let model = makeModel(history: revoked)
        await link(model)
        await model.transferHistory()
        XCTAssertEqual(model.notice, .historyDeviceGone)
        XCTAssertFalse(model.notice?.isSuccess ?? true)

        let failing = RecordingHistory(failure: .failed)
        let other = makeModel(history: failing)
        await link(other)
        await other.transferHistory()
        XCTAssertEqual(other.notice, .couldNotTransferHistory)
        XCTAssertEqual(other.notice?.message, "Could not send your message history. Nothing was shared.")
    }

    /// A second link cannot start while a decision is being carried out: its own dialog would come up and its
    /// buttons would do nothing (the decision refuses to run while another one does).
    func testLinkNewDeviceIsDisabledWhileHistoryIsBeingSent() async {
        let arrived = expectation(description: "the transfer reached the history seam")
        let history = GatedHistory { arrived.fulfill() }
        let model = makeModel(history: history)
        await link(model)
        XCTAssertTrue(model.canLinkNewDevice, "a free slot and no transfer: Link new device is live")

        let decision = Task { await model.transferHistory() }
        await fulfillment(of: [arrived], timeout: 5)

        XCTAssertTrue(model.isTransferringHistory)
        XCTAssertFalse(model.canLinkNewDevice, "Link new device stays disabled while history is being sent")
        model.beginScanning()
        XCTAssertFalse(model.isScanning, "no scanner while history is being sent")
        model.scanned(LinkingQRPayload.text(address: "def", publicKey: Self.newDeviceKey))
        await model.confirmLink()
        XCTAssertNil(model.pendingHistoryDevice, "no second decision raised during the transfer")

        history.release()
        await decision.value
        XCTAssertEqual(model.notice, .historyTransferred)
        XCTAssertTrue(model.canLinkNewDevice, "Link new device comes back once the transfer ended")
    }

    func testWithoutAHistoryServiceNoDecisionIsOffered() async {
        let model = makeModel(history: nil)
        await link(model)
        XCTAssertNil(model.pendingHistoryDevice)
    }

    func testTheCopyNamesTheFortyFiveDayWindow() {
        XCTAssertEqual(LinkedDevicesPresenter.historyTitle, "Transfer message history?")
        XCTAssertTrue(LinkedDevicesPresenter.historyMessage.contains("last 45 days"))
        XCTAssertEqual(LinkedDevicesPresenter.historyStartFreshButton, "Start fresh")
        XCTAssertEqual(LinkedDevicesPresenter.historyCancelButton, "Cancel")
    }
}
