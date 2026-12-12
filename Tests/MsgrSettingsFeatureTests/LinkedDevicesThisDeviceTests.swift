import Foundation
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-32.8-IOS: Settings › Linked devices › "Unlink this iPad" — the row exists only with the shell's seam, the
/// confirmation raises it and Cancel calls nothing, a confirmed unlink hands off to the seam (which asks the server
/// first and erases the device), and a refusal says so and keeps everything.
@MainActor
final class LinkedDevicesThisDeviceTests: XCTestCase {
    private actor Recorder: ThisDeviceUnlinking {
        private(set) var calls = 0
        private let failure: ThisDeviceUnlinkError?
        private let started: (@Sendable () -> Void)?
        private let gate: AsyncStream<Void>?

        init(
            failure: ThisDeviceUnlinkError? = nil,
            started: (@Sendable () -> Void)? = nil,
            gate: AsyncStream<Void>? = nil
        ) {
            self.failure = failure
            self.started = started
            self.gate = gate
        }

        func unlinkThisDevice() async throws(ThisDeviceUnlinkError) {
            calls += 1
            started?()
            if let gate {
                for await _ in gate {
                    break
                }
            }
            if let failure {
                throw failure
            }
        }
    }

    private func model(_ seam: (any ThisDeviceUnlinking)?) -> LinkedDevicesModel {
        let service = PrivacySettingsFixture.DeviceService()
        return LinkedDevicesModel(listing: service, linking: service, thisDevice: seam)
    }

    func testTheRowIsOfferedOnlyWithTheSeam() {
        XCTAssertFalse(model(nil).offersUnlinkThisDevice)
        XCTAssertTrue(model(Recorder()).offersUnlinkThisDevice)
    }

    func testWithoutTheSeamNothingCanBeRequestedOrConfirmed() async {
        let phone = model(nil)

        phone.requestUnlinkThisDevice()
        XCTAssertFalse(phone.pendingUnlinkThisDevice, "a phone never raises the confirmation")
        let confirmed = await phone.confirmUnlinkThisDevice()

        XCTAssertFalse(confirmed)
        XCTAssertNil(phone.notice)
    }

    func testTheRowOnlyRaisesTheConfirmationAndCancelCallsNothing() async {
        let seam = Recorder()
        let model = model(seam)

        model.requestUnlinkThisDevice()
        XCTAssertTrue(model.pendingUnlinkThisDevice)
        model.cancelUnlinkThisDevice()

        XCTAssertFalse(model.pendingUnlinkThisDevice)
        let calls = await seam.calls
        XCTAssertEqual(calls, 0)
    }

    func testConfirmingHandsTheUnlinkToTheSeamOnce() async {
        let seam = Recorder()
        let model = model(seam)
        model.requestUnlinkThisDevice()

        let confirmed = await model.confirmUnlinkThisDevice()

        XCTAssertTrue(confirmed)
        XCTAssertFalse(model.pendingUnlinkThisDevice)
        let calls = await seam.calls
        XCTAssertEqual(calls, 1)
        XCTAssertNil(model.notice)
    }

    func testARefusedUnlinkShowsTheNoticeAndASecondConfirmationRunsAgain() async {
        let seam = Recorder(failure: .failed)
        let model = model(seam)

        let first = await model.confirmUnlinkThisDevice()

        XCTAssertFalse(first)
        XCTAssertEqual(model.notice, .couldNotUnlinkThisDevice)
        XCTAssertEqual(model.notice?.message, "Couldn't unlink this iPad. Try again.")
        XCTAssertFalse(model.notice?.isSuccess ?? true)
        _ = await model.confirmUnlinkThisDevice()
        let calls = await seam.calls
        XCTAssertEqual(calls, 2)
    }

    /// A second tap while the first is still running never starts a second unlink.
    func testAConfirmationWhileOneRunsDoesNothing() async {
        let started = expectation(description: "the seam was entered")
        let (gate, release) = AsyncStream<Void>.makeStream()
        let seam = Recorder(started: { started.fulfill() }, gate: gate)
        let model = model(seam)

        let running = Task { await model.confirmUnlinkThisDevice() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(model.isUnlinkingThisDevice)
        let second = await model.confirmUnlinkThisDevice()
        release.yield()
        let first = await running.value

        XCTAssertFalse(second)
        XCTAssertTrue(first)
        let calls = await seam.calls
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(model.isUnlinkingThisDevice)
    }

    func testTheCopy() {
        XCTAssertEqual(LinkedDevicesPresenter.unlinkThisDeviceRow, "Unlink this iPad")
        XCTAssertEqual(LinkedDevicesPresenter.unlinkThisDeviceTitle, "Unlink this iPad?")
        XCTAssertEqual(
            LinkedDevicesPresenter.unlinkThisDeviceMessage,
            "This iPad's messages, attachments and keys are erased. Your phone keeps everything."
        )
        XCTAssertEqual(LinkedDevicesPresenter.unlinkThisDeviceConfirm, "Unlink")
        XCTAssertEqual(LinkedDevicesPresenter.unlinkThisDeviceCancel, "Cancel")
    }
}
