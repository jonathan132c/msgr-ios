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
        XCTAssertEqual(model.thisDevice?.id, 2)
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
        XCTAssertNil(model.thisDevice)
        XCTAssertNil(model.notice)
    }
}
