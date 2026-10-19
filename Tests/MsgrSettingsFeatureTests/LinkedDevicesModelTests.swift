import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-7.3-IOS: the Linked devices screen's model — the count and rows from `GET /devices`, the 5-device limit,
/// unlink only after the confirmation (a real `DELETE /v1/devices/3` through `ClientDeviceList`), QR refusal before any
/// request, and the post-link poll (every 2 s for 60 s) on an injected sleeper, never a real clock.
@MainActor
final class LinkedDevicesModelTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")
    private static let newDeviceKey = Data([0x05] + Array(repeating: 0x7B, count: 32))

    private static func device(_ id: Int, _ name: String? = nil) -> LinkedDeviceInfo {
        LinkedDeviceInfo(
            id: id,
            name: name ?? "Device \(id)",
            linkedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastActive: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    private static let five = (1 ... 5).map { device($0) }

    private func makeModel(
        listing: any DeviceListing,
        linking: any DeviceLinking = ScriptedLinking(),
        sleeper: RecordingSleeper = RecordingSleeper(),
        clock: ManualNow = ManualNow(),
        onCountChanged: @escaping @MainActor (Int) -> Void = { _ in }
    ) -> LinkedDevicesModel {
        LinkedDevicesModel(
            listing: listing,
            linking: linking,
            sleep: { try await sleeper.sleep($0) },
            now: { clock.now },
            onCountChanged: onCountChanged
        )
    }

    private static var code: String {
        LinkingQRPayload.text(address: "abc", publicKey: newDeviceKey)
    }

    /// Scans the linking code and accepts the "Link this device?" confirmation.
    private func scanAndConfirm(_ model: LinkedDevicesModel) async {
        model.scanned(Self.code)
        XCTAssertNotNil(model.pendingLink, "the confirmation did not come up")
        await model.confirmLink()
    }

    // MARK: - AC3 (the half swift test reaches)

    func testFiveDevicesListFourRowsAndDisableLinkingWithTheLimitCopy() async {
        let counts = CountRecorder()
        let model = makeModel(listing: ScriptedListing(Self.five), onCountChanged: { counts.values.append($0) })

        await model.load()

        XCTAssertEqual(model.count, 5)
        XCTAssertEqual(counts.values, [5], "the Privacy row hears the count")
        XCTAssertEqual(model.linkedDevices.map(\.id), [2, 3, 4, 5], "this phone is counted, never listed")
        XCTAssertFalse(model.canLinkNewDevice)
        XCTAssertEqual(model.limitMessage, "You've reached the limit of 5 devices")
        model.beginScanning()
        XCTAssertFalse(model.isScanning, "the scanner opened at the limit")
        XCTAssertEqual(model.notice?.message, "You've reached the limit of 5 devices")
        XCTAssertEqual(LinkedDevicesPresenter.countText(model.count), "5 of 5")
    }

    func testUnderTheLimitLinkingIsOfferedAndTheScannerOpens() async {
        let model = makeModel(listing: ScriptedListing([Self.device(1), Self.device(2)]))
        XCTAssertFalse(model.canLinkNewDevice, "nothing is offered before the list loaded")

        await model.load()

        XCTAssertTrue(model.canLinkNewDevice)
        XCTAssertNil(model.limitMessage)
        model.beginScanning()
        XCTAssertTrue(model.isScanning)
    }

    func testAFailedLoadSaysSo() async {
        let model = makeModel(listing: ScriptedListing(failing: true))
        await model.load()
        XCTAssertEqual(model.notice, .couldNotLoad)
        XCTAssertFalse(model.hasLoaded)
    }

    // MARK: - AC4

    func testUnlinkDeletesDevice3OnlyAfterTheConfirmationAndTheRowGoesOn200() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let counts = CountRecorder()
        let model = makeModel(
            listing: DeleteThroughClient(devices: Self.five, client: ClientDeviceList(client: client)),
            onCountChanged: { counts.values.append($0) }
        )
        await model.load()

        model.requestUnlink(deviceId: 3)
        XCTAssertEqual(model.pendingUnlink?.id, 3, "the confirmation is up")
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty, "nothing is sent before the confirmation")

        let unlinked = await model.confirmUnlink()

        XCTAssertTrue(unlinked)
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path(), "/v1/devices/3")
        XCTAssertEqual(model.linkedDevices.map(\.id), [2, 4, 5], "device 3's row is gone")
        XCTAssertEqual(counts.values, [5, 4], "the Privacy row follows")
        XCTAssertNil(model.pendingUnlink)
        XCTAssertTrue(model.canLinkNewDevice, "a free slot re-enables linking")
    }

    func testACancelledConfirmationSendsNothingAndAFailedUnlinkKeepsTheRow() async {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 500), credential: credential)
        let model = makeModel(listing: DeleteThroughClient(
            devices: Self.five,
            client: ClientDeviceList(client: client)
        ))
        await model.load()

        model.requestUnlink(deviceId: 3)
        model.cancelUnlink()
        let nothing = await model.confirmUnlink()
        XCTAssertFalse(nothing)
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty, "a cancelled unlink reached the server")

        model.requestUnlink(deviceId: 3)
        let unlinked = await model.confirmUnlink()

        XCTAssertFalse(unlinked)
        XCTAssertEqual(StubURLProtocol.requests(host: host).count, 1)
        XCTAssertEqual(model.linkedDevices.map(\.id), [2, 3, 4, 5], "the row went without a 2xx")
        XCTAssertEqual(model.notice, .couldNotUnlink)
    }

    /// The confirmation dialog's dismissal clears `pendingUnlink` (through `cancelUnlink`) before its button's task
    /// runs; the device the dialog was presented for still unlinks.
    func testConfirmingAfterTheDialogDismissedStillUnlinksThePresentedDevice() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let model = makeModel(listing: DeleteThroughClient(
            devices: Self.five,
            client: ClientDeviceList(client: client)
        ))
        await model.load()

        model.requestUnlink(deviceId: 3)
        let presented = try XCTUnwrap(model.pendingUnlink)
        model.cancelUnlink()
        let unlinked = await model.confirmUnlink(presented)

        XCTAssertTrue(unlinked)
        XCTAssertEqual(StubURLProtocol.requests(host: host).first?.url?.path(), "/v1/devices/3")
        XCTAssertEqual(model.linkedDevices.map(\.id), [2, 4, 5], "device 3's row is gone")
    }

    func testThePhoneItselfIsNeverOfferedForUnlink() async {
        let model = makeModel(listing: ScriptedListing(Self.five))
        await model.load()
        model.requestUnlink(deviceId: 1)
        XCTAssertNil(model.pendingUnlink)
        let unlinked = await model.confirmUnlink(Self.device(1))
        XCTAssertFalse(unlinked, "the phone itself was unlinked")
    }

    // MARK: - Scanning and linking

    func testAnythingButAMsgrLinkingCodeIsRefusedBeforeAnyRequest() async {
        let linking = ScriptedLinking()
        let model = makeModel(listing: ScriptedListing([Self.device(1)]), linking: linking)
        await model.load()

        model.scanned("https://link?address=abc&key=x")

        XCTAssertEqual(model.notice?.message, "That's not a msgr linking code")
        XCTAssertNil(model.pendingLink, "a refused code asked to link")
        await model.confirmLink()
        XCTAssertEqual(linking.linked, [], "a refused code reached the linker")
    }

    func testAfterALinkThePollFindsTheNewDeviceAndSaysLinked() async {
        let listing = ScriptedListing([Self.device(1)], then: [
            [Self.device(1)],
            [Self.device(1), Self.device(2, "Rowan's MacBook")],
        ])
        let linking = ScriptedLinking()
        let sleeper = RecordingSleeper()
        let model = makeModel(listing: listing, linking: linking, sleeper: sleeper)
        await model.load()

        await scanAndConfirm(model)

        XCTAssertEqual(linking.linked.map(\.address), ["abc"])
        XCTAssertEqual(model.notice, .linked(name: "Rowan's MacBook"))
        XCTAssertEqual(model.notice?.message, "Linked: Rowan's MacBook")
        XCTAssertEqual(sleeper.slept, [.seconds(2), .seconds(2)], "polled every 2 s until it appeared")
        XCTAssertEqual(model.count, 2)
        XCTAssertFalse(model.isLinking)
    }

    func testANewDeviceThatNeverAppearsTimesOutAfter60Seconds() async {
        let listing = ScriptedListing([Self.device(1)])
        let sleeper = RecordingSleeper()
        let model = makeModel(listing: listing, sleeper: sleeper)
        await model.load()

        await scanAndConfirm(model)

        XCTAssertEqual(model.notice?.message, "The other device didn't finish linking")
        XCTAssertEqual(sleeper.slept.count, 30, "every 2 s for 60 s")
        XCTAssertEqual(sleeper.slept.reduce(.zero, +), .seconds(60))
    }

    func testA409ShowsTheLimitCopyAndDoesNotPoll() async {
        let sleeper = RecordingSleeper()
        let model = makeModel(
            listing: ScriptedListing([Self.device(1)]),
            linking: ScriptedLinking(failure: .limitReached),
            sleeper: sleeper
        )
        await model.load()

        await scanAndConfirm(model)

        XCTAssertEqual(model.notice?.message, "You've reached the limit of 5 devices")
        XCTAssertTrue(sleeper.slept.isEmpty)
    }

    func testAnyOtherLinkFailureSaysSo() async {
        let model = makeModel(listing: ScriptedListing([Self.device(1)]), linking: ScriptedLinking(failure: .failed))
        await model.load()
        await scanAndConfirm(model)
        XCTAssertEqual(model.notice, .couldNotLink)
    }

    // MARK: - Presenter

    func testRowsReadNameLinkedDateAndLastActive() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let now = Date(timeIntervalSince1970: 1_700_000_000 + 3 * 3600)
        let rows = LinkedDevicesPresenter.rows(
            [
                Self.device(1),
                LinkedDeviceInfo(
                    id: 3,
                    name: "  ",
                    linkedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    lastActive: Date(timeIntervalSince1970: 1_700_000_000 + 3600)
                ),
                Self.device(2, "Office iMac"),
            ],
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX")
        )

        XCTAssertEqual(rows.map(\.id), [2, 3])
        XCTAssertEqual(rows.map(\.name), ["Office iMac", "New device"])
        XCTAssertEqual(rows.first?.linkedText, "Linked Nov 14, 2023")
        XCTAssertEqual(rows.last?.lastActiveText, "Last active 2 hours ago")
        XCTAssertEqual(rows.first?.accessibilityIdentifier, "linked-device-row-2")
    }
}

// The doubles live in LinkedDevicesTestDoubles.swift, shared with LinkedDevicesFollowUpTests.
