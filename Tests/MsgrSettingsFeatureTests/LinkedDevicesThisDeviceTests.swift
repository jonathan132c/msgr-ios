import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-32.15-IOS AC2: in linked-device mode the Linked devices model shows this iPad's own link status rather than the
/// phone's list, and links and unlinks nothing. A FAILED `GET /devices` (`couldNotLoad`) stays distinct from a
/// successful one that does not list this device (`notListed`).
@MainActor
final class LinkedDevicesThisDeviceTests: XCTestCase {
    private static let newDeviceKey = Data([0x05] + Array(repeating: 0x7B, count: 32))

    private static func device(_ id: Int, _ name: String) -> LinkedDeviceInfo {
        LinkedDeviceInfo(
            id: id,
            name: name,
            linkedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastActive: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    /// The phone (1), this iPad (2) and a laptop (3).
    private static let account = [device(1, "iPhone"), device(2, "iPad"), device(3, "Laptop")]

    private func makeModel(
        listing: any DeviceListing,
        linking: any DeviceLinking = ScriptedLinking(),
        scope: LinkedDevicesScope = .thisDevice(id: 2),
        counts: CountRecorder = CountRecorder()
    ) -> LinkedDevicesModel {
        LinkedDevicesModel(
            listing: listing,
            linking: linking,
            scope: scope,
            onCountChanged: { counts.values.append($0) }
        )
    }

    func testLinkedModeShowsThisIPadsOwnStatusNotThePhonesList() async {
        let counts = CountRecorder()
        let model = makeModel(listing: ScriptedListing(Self.account), counts: counts)
        XCTAssertNil(model.thisDeviceStatus, "nothing is claimed before the first load")

        await model.load()

        XCTAssertEqual(model.linkedDevices, [], "the phone's list is never shown on a linked iPad")
        XCTAssertEqual(model.devices.map(\.id), [2], "a linked iPad keeps only its own entry of the phone's list")
        XCTAssertEqual(model.ownDevice?.id, 2)
        XCTAssertEqual(
            model.thisDeviceStatus,
            .linked(
                name: "iPad",
                linkedAt: Date(timeIntervalSince1970: 1_700_000_000),
                lastActive: Date(timeIntervalSince1970: 1_700_000_100)
            )
        )
        XCTAssertFalse(model.canLinkNewDevice)
        XCTAssertFalse(model.showsEmptyState)
        XCTAssertNil(model.limitMessage)
        XCTAssertEqual(counts.values, [], "the phone's device count is not reported to this device's Privacy row")
        let row = model.thisDeviceRow(
            now: Date(timeIntervalSince1970: 1_700_000_100),
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US")
        )
        XCTAssertEqual(row?.name, "iPad")
        XCTAssertEqual(row?.linkedText.hasPrefix("Linked "), true)
        XCTAssertEqual(row?.lastActiveText.hasPrefix("Last active "), true)
    }

    func testPhoneScopeStillListsTheAccountsDevices() async {
        let model = makeModel(listing: ScriptedListing(Self.account), scope: .account)
        await model.load()
        XCTAssertEqual(model.linkedDevices.map(\.id), [2, 3])
        XCTAssertNil(model.thisDeviceStatus)
        XCTAssertTrue(model.canLinkNewDevice)
    }

    func testLinkedModeRefusesLinkAndUnlink() async {
        let linking = ScriptedLinking()
        let model = makeModel(listing: ScriptedListing(Self.account), linking: linking)
        await model.load()

        model.beginScanning()
        XCTAssertFalse(model.isScanning)
        model.scanned(LinkingQRPayload.text(address: "abc", publicKey: Self.newDeviceKey))
        XCTAssertNil(model.pendingLink, "a scan on a linked device raises no confirmation")
        XCTAssertNil(model.notice)
        await model.confirmLink()
        if let payload = try? LinkingQRPayload(LinkingQRPayload.text(address: "abc", publicKey: Self.newDeviceKey)) {
            await model.link(payload)
        }
        XCTAssertTrue(linking.linked.isEmpty, "a linked device linked another device")

        model.requestUnlink(deviceId: 3)
        XCTAssertNil(model.pendingUnlink)
        let unlinked = await model.confirmUnlink(Self.device(3, "Laptop"))
        XCTAssertFalse(unlinked)
        XCTAssertEqual(model.devices.map(\.id), [2], "nothing was removed")
    }

    /// A failed read is `couldNotLoad` with no status; a successful read that omits this device is `notListed`.
    func testLoadFailureIsCouldNotLoadNotNotListed() async {
        let model = makeModel(listing: ScriptedListing(failing: true))
        await model.load()
        XCTAssertEqual(model.notice, .couldNotLoad)
        XCTAssertNil(model.thisDeviceStatus, "a failed load must not read as 'no longer linked'")
        XCTAssertTrue(model.shouldOfferRetry)
    }

    func testOwnIdAbsentReadsNotListed() async {
        let model = makeModel(listing: ScriptedListing([Self.device(1, "iPhone"), Self.device(3, "Laptop")]))
        await model.load()
        XCTAssertEqual(model.thisDeviceStatus, .notListed)
        XCTAssertNil(model.ownDevice)
        XCTAssertNil(model.notice)
    }

    // MARK: - MSGR-32.8-IOS: Unlink this iPad

    // Settings › Linked devices › "Unlink this iPad" — the row exists only with the shell's seam, the confirmation
    // raises it and Cancel calls nothing, a confirmed unlink hands off to the seam (which asks the server first and
    // erases the device), and a refusal says so and keeps everything.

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
