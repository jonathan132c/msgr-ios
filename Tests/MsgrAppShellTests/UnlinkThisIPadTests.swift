import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrSettingsFeature
import XCTest

/// MSGR-32.8-IOS AC3: when "Unlink this iPad" is confirmed, the SAME wipe runs after the server call. The server is
/// asked first (`DELETE /v1/devices/{id}`); only an answer that leaves nothing to revoke remotely lets the erase run.
@MainActor
final class UnlinkThisIPadTests: XCTestCase {
    private let deleteRoute = "DELETE /v1/devices/2"

    func testTheWipeRunsAfterTheServerCallAndThenShowsTheLinkScreen() async throws {
        let rig = try UnlinkRig()
        rig.server.on(deleteRoute, RouteResponse(status: 204, body: Data()))
        XCTAssertEqual(rig.fixture.survivors().isEmpty, false)

        let outcome = await rig.unlink.confirmedUnlinkThisDevice()

        XCTAssertEqual(outcome, .unlinked)
        XCTAssertEqual(rig.server.requests(deleteRoute).count, 1)
        XCTAssertEqual(
            rig.deletesSeenWhenStopped, 1,
            "the DELETE had already been answered when the services were told to stop, so before the wipe"
        )
        XCTAssertEqual(rig.log.events, ["stop", "wipe", "present"])
        XCTAssertEqual(rig.fixture.survivors(), [])
        XCTAssertEqual(rig.survivorsWhenPresented, [])
    }

    /// The same wipe: a notice and a confirmed unlink end in exactly the same sequence through the same routine.
    func testTheConfirmedPathAndTheNoticePathRunTheSameWipe() async throws {
        let confirmed = try UnlinkRig()
        confirmed.server.on(deleteRoute, RouteResponse(status: 204, body: Data()))
        let notice = try UnlinkRig()

        await confirmed.unlink.confirmedUnlinkThisDevice()
        await notice.unlink.noticeArrived()

        XCTAssertEqual(confirmed.log.events, notice.log.events)
        XCTAssertEqual(confirmed.fixture.survivors(), notice.fixture.survivors())
        XCTAssertEqual(confirmed.fixture.keychain.deletes, notice.fixture.keychain.deletes)
    }

    /// 204, 401 and 404 mean the server holds no such device (any more): nothing is left to revoke, so the device
    /// erases itself. A transport error, a 5xx and a 403 do not: nothing is erased and nothing claims an unlink.
    func testOnlyAnAnswerThatLeavesNothingToRevokeLetsTheWipeRun() async throws {
        let wiping: [(String, RouteResponse)] = [
            ("204", RouteResponse(status: 204, body: Data())),
            ("401", .json(401, "{}")),
            ("404", .json(404, "{}")),
        ]
        let refusing: [(String, RouteResponse)] = [
            ("transport error", .transportFailure),
            ("500", .json(500, "{}")),
            ("503", .json(503, "{}")),
            ("403", .json(403, #"{"error":{"code":"NOT_PRIMARY"}}"#)),
        ]
        for (name, response) in wiping {
            let rig = try UnlinkRig()
            rig.server.on(deleteRoute, response)
            let outcome = await rig.unlink.confirmedUnlinkThisDevice()
            XCTAssertEqual(outcome, .unlinked, name)
            XCTAssertEqual(rig.fixture.survivors(), [], name)
        }
        for (name, response) in refusing {
            let rig = try UnlinkRig()
            rig.server.on(deleteRoute, response)
            let survivors = rig.fixture.survivors()

            let outcome = await rig.unlink.confirmedUnlinkThisDevice()

            XCTAssertEqual(outcome, .notUnlinked, name)
            XCTAssertEqual(rig.server.requests(deleteRoute).count, 1, name)
            XCTAssertEqual(rig.log.events, [], "\(name): nothing may stop or erase")
            XCTAssertEqual(rig.fixture.survivors(), survivors, name)
            XCTAssertEqual(rig.presented, 0, name)
            XCTAssertFalse(rig.unlink.isFinished, name)
        }
    }

    /// A wipe whose marker could not be written deleted nothing (the credential and dbKey are still there), so the
    /// device must not show the link screen as if it were erased, must stay able to erase on a later trigger, and the
    /// Settings seam must report the failure.
    func testAWipeThatCouldNotStartShowsNoLinkScreenAndCanRunAgain() async throws {
        let rig = try UnlinkRig()
        rig.server.on(deleteRoute, RouteResponse(status: 204, body: Data()))
        let marker = rig.fixture.root.appendingPathComponent(DeviceWipe.markerName)
        // A directory where the marker file goes: `createFile` cannot write it.
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        let model = LinkedDevicesModel(
            listing: NoDevices(), linking: NoLinking(), thisDevice: LiveThisDeviceUnlinking(unlink: rig.unlink)
        )

        let confirmed = await model.confirmUnlinkThisDevice()

        XCTAssertFalse(confirmed, "an erase that deleted nothing was reported as an unlink")
        XCTAssertEqual(model.notice, .couldNotUnlinkThisDevice)
        XCTAssertEqual(rig.presented, 0, "the link screen was shown over a device that still holds its account")
        XCTAssertFalse(rig.unlink.isFinished, "a coordinator that erased nothing ignores every later trigger")
        XCTAssertNotNil(try rig.fixture.keychain.get(.dbKey))
        XCTAssertEqual(
            rig.log.events, [],
            "the marker is checked before anything stops: a device that keeps its account keeps its services"
        )

        try FileManager.default.removeItem(at: marker)
        rig.server.on(deleteRoute, .json(404, "{}"))
        let outcome = await rig.unlink.confirmedUnlinkThisDevice()

        XCTAssertEqual(outcome, .unlinked, "the retry must run the erase again")
        XCTAssertEqual(rig.presented, 1)
        XCTAssertEqual(rig.fixture.survivors(), [])
    }

    func testAPhoneNeverUnlinksItself() async throws {
        let rig = try UnlinkRig(mode: .phone, deviceId: 1)

        let outcome = await rig.unlink.confirmedUnlinkThisDevice()

        XCTAssertEqual(outcome, .ignored)
        XCTAssertEqual(rig.server.requests.count, 0)
    }

    // MARK: - The Settings seam over the coordinator

    func testTheSettingsSeamThrowsOnlyWhenTheServerDidNotAcceptTheUnlink() async throws {
        let refused = try UnlinkRig()
        refused.server.on(deleteRoute, .json(500, "{}"))
        do throws(ThisDeviceUnlinkError) {
            try await LiveThisDeviceUnlinking(unlink: refused.unlink).unlinkThisDevice()
            XCTFail("a refused unlink must throw")
        } catch {
            XCTAssertEqual(error, .failed)
        }

        let accepted = try UnlinkRig()
        accepted.server.on(deleteRoute, RouteResponse(status: 204, body: Data()))
        try await LiveThisDeviceUnlinking(unlink: accepted.unlink).unlinkThisDevice()
        XCTAssertEqual(accepted.fixture.survivors(), [])
    }

    /// Settings › Linked devices end to end over the production seam: confirm → DELETE → erase; Cancel sends nothing.
    func testConfirmingInTheLinkedDevicesModelRunsTheWipeAndCancelRunsNothing() async throws {
        let rig = try UnlinkRig()
        rig.server.on(deleteRoute, RouteResponse(status: 204, body: Data()))
        let model = LinkedDevicesModel(
            listing: NoDevices(), linking: NoLinking(), thisDevice: LiveThisDeviceUnlinking(unlink: rig.unlink)
        )

        model.requestUnlinkThisDevice()
        XCTAssertTrue(model.pendingUnlinkThisDevice)
        model.cancelUnlinkThisDevice()
        XCTAssertFalse(model.pendingUnlinkThisDevice)
        XCTAssertEqual(rig.server.requests.count, 0, "Cancel sends no request")
        XCTAssertEqual(rig.log.events, [], "Cancel erases nothing")

        model.requestUnlinkThisDevice()
        let confirmed = await model.confirmUnlinkThisDevice()

        XCTAssertTrue(confirmed)
        XCTAssertEqual(rig.server.requests(deleteRoute).count, 1)
        XCTAssertEqual(rig.log.events, ["stop", "wipe", "present"])
        XCTAssertEqual(rig.fixture.survivors(), [])
    }

    func testARefusedUnlinkShowsTheNoticeAndKeepsEverything() async throws {
        let rig = try UnlinkRig()
        rig.server.on(deleteRoute, .transportFailure)
        let survivors = rig.fixture.survivors()
        let model = LinkedDevicesModel(
            listing: NoDevices(), linking: NoLinking(), thisDevice: LiveThisDeviceUnlinking(unlink: rig.unlink)
        )

        let confirmed = await model.confirmUnlinkThisDevice()

        XCTAssertFalse(confirmed)
        XCTAssertEqual(model.notice, .couldNotUnlinkThisDevice)
        XCTAssertEqual(model.notice?.message, "Couldn't unlink this iPad. Try again.")
        XCTAssertEqual(rig.fixture.survivors(), survivors)
        XCTAssertEqual(rig.log.events, [])
    }

    private struct NoDevices: DeviceListing {
        func devices() async throws -> [LinkedDeviceInfo] {
            []
        }

        func unlink(deviceId _: Int) async throws {}
    }

    private struct NoLinking: DeviceLinking {
        func link(_: LinkingQRPayload) async throws(DeviceLinkError) {}
    }
}
