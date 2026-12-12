import Foundation
import MsgrAPI
@testable import MsgrAppShell
import XCTest

/// MSGR-32.8-IOS AC2: when the server rejects the linked credential as unlinked, the encrypted database, the Keychain
/// items, the attachments AND the caches are erased and the link screen is shown. The server answers every auth
/// failure with one 401, so the rejection is only believed after ONE probe (`GET /v1/devices`) says 401 too.
@MainActor
final class DeviceUnlinkRejectionTests: XCTestCase {
    private func devices(_ rig: UnlinkRig) -> [URLRequest] {
        rig.server.requests("GET /v1/devices")
    }

    /// The production path: a device-auth request (the delivery drain) answered 401 fires the client's signal, the
    /// relay hands it to the coordinator, the probe answers 401, and everything is erased.
    func testARejectedDrainThatTheProbeConfirmsErasesEverythingAndShowsTheLinkScreen() async throws {
        let rig = try UnlinkRig()
        rig.server.on("GET /v1/devices", .json(401, #"{"error":{"code":"UNAUTHORIZED"}}"#))
        let relay = DeviceUnlinkRelay()
        relay.attach(rig.unlink)
        let drain = RouteStubURLProtocol.makeServer(credential: rig.credential, credentialRejection: relay.signal)
        drain.on("GET /v1/messages", .json(401, #"{"error":{"code":"UNAUTHORIZED"}}"#))
        let presented = expectation(description: "the link screen was asked for")
        rig.onPresent = { presented.fulfill() }
        XCTAssertEqual(rig.fixture.survivors().isEmpty, false, "the seeded store, caches included, is there")

        do throws(MsgrAPIError) {
            _ = try await drain.client.fetchMessages()
            XCTFail("the 401 must still throw")
        } catch {
            XCTAssertEqual(error, .unauthorized)
        }
        await fulfillment(of: [presented], timeout: 20)

        XCTAssertEqual(rig.fixture.survivors(), [], "database, keys, attachments and caches all erased")
        XCTAssertEqual(rig.log.events, ["stop", "wipe", "present"])
        XCTAssertEqual(rig.survivorsWhenPresented, [])
        XCTAssertEqual(devices(rig).count, 1, "exactly one probe")
        XCTAssertEqual(rig.fixture.notifications.removedDelivered, 1)
        XCTAssertEqual(rig.fixture.notifications.removedPending, 1)
    }

    /// The boundary. A 403 `NOT_PRIMARY` (what every linked device gets), a 200, a 5xx and a transport error each leave
    /// the store byte for byte as it was: nothing proves the server unlinked this device.
    func testAProbeThatDoesNotSayRevokedErasesNothing() async throws {
        let answers: [(String, RouteResponse)] = [
            ("403 NOT_PRIMARY", .json(403, #"{"error":{"code":"NOT_PRIMARY"}}"#)),
            ("200", .json(200, #"{"devices":[]}"#)),
            ("500", .json(500, "{}")),
            ("transport error", .transportFailure),
        ]
        for (name, response) in answers {
            let rig = try UnlinkRig()
            rig.server.on("GET /v1/devices", response)
            let databaseBytes = try Data(contentsOf: rig.fixture.databaseURL)
            let survivors = rig.fixture.survivors()

            let outcome = await rig.unlink.credentialRejected()

            XCTAssertEqual(outcome, .ignored, name)
            XCTAssertEqual(devices(rig).count, 1, "\(name): the probe was sent")
            XCTAssertEqual(rig.log.events, [], name)
            XCTAssertEqual(rig.presented, 0, name)
            XCTAssertEqual(rig.fixture.survivors(), survivors, name)
            XCTAssertEqual(try Data(contentsOf: rig.fixture.databaseURL), databaseBytes, "\(name): the store changed")
            XCTAssertEqual(rig.fixture.keychain.deletes, [], name)
            XCTAssertFalse(rig.unlink.isFinished, name)
        }
    }

    /// A phone (or the primary device id) never probes and never erases: its 401 stays the Re-register screen.
    func testAPhoneSendsNoProbeAndErasesNothing() async throws {
        for (mode, deviceId) in [(AccountMode.phone, 1), (.phone, 2), (.pad, 1)] {
            let rig = try UnlinkRig(mode: mode, deviceId: deviceId)
            rig.server.on("GET /v1/devices", .json(401, "{}"))
            let survivors = rig.fixture.survivors()

            let outcome = await rig.unlink.credentialRejected()

            XCTAssertEqual(outcome, .ignored)
            XCTAssertEqual(rig.server.requests.count, 0, "\(mode) \(deviceId) sent a request")
            XCTAssertEqual(rig.fixture.survivors(), survivors)
        }
    }

    /// A notice and a rejection arriving together run ONE erase and ask for the link screen once.
    func testANoticeAndARejectionTogetherEraseOnce() async throws {
        let rig = try UnlinkRig()
        rig.server.on("GET /v1/devices", .json(401, "{}"))

        async let notice = rig.unlink.noticeArrived()
        async let rejection = rig.unlink.credentialRejected()
        _ = await (notice, rejection)

        XCTAssertEqual(rig.log.events.filter { $0 == "wipe" }.count, 1)
        XCTAssertEqual(rig.presented, 1)
        XCTAssertEqual(rig.fixture.survivors(), [])
        let again = await rig.unlink.noticeArrived()
        XCTAssertEqual(again, .ignored, "a wiped coordinator ignores every later trigger")
        XCTAssertEqual(rig.presented, 1)
    }

    /// A rejection whose probe answers only after a notice's erase finished never erases a second time.
    func testAProbeThatAnswersAfterTheNoticeErasedDoesNotEraseAgain() async throws {
        let rig = try UnlinkRig()
        rig.server.on("GET /v1/devices", .json(401, "{}"))
        let parked = expectation(description: "the probe reached the server")
        rig.server.hold("GET /v1/devices") { parked.fulfill() }

        let rejection = Task { await rig.unlink.credentialRejected() }
        await fulfillment(of: [parked], timeout: 5)
        let notice = await rig.unlink.noticeArrived()
        rig.server.release("GET /v1/devices")
        _ = await rejection.value

        XCTAssertEqual(notice, .unlinked)
        XCTAssertEqual(rig.log.events.filter { $0 == "wipe" }.count, 1)
        XCTAssertEqual(rig.presented, 1)
    }

    /// Several rejections while the probe is out (a drain and a prekey upload fail together) send one probe.
    func testRejectionsWhileTheProbeIsOutShareIt() async throws {
        let rig = try UnlinkRig()
        rig.server.on("GET /v1/devices", .json(403, "{}"))
        let parked = expectation(description: "the probe reached the server")
        rig.server.hold("GET /v1/devices") { parked.fulfill() }

        let first = Task { await rig.unlink.credentialRejected() }
        await fulfillment(of: [parked], timeout: 5)
        let second = await rig.unlink.credentialRejected()
        rig.server.release("GET /v1/devices")
        let firstOutcome = await first.value

        XCTAssertEqual(second, .ignored, "the probe in flight covers it")
        XCTAssertEqual(firstOutcome, .ignored)
        XCTAssertEqual(devices(rig).count, 1)
    }

    func testTheProbeClassificationMatchesTheServersAnswers() {
        XCTAssertEqual(DeviceUnlink.verdict(nil), .stillLinked)
        XCTAssertEqual(DeviceUnlink.verdict(.unauthorized), .revoked)
        XCTAssertEqual(DeviceUnlink.verdict(.http(status: 403, body: Data())), .stillLinked)
        XCTAssertEqual(DeviceUnlink.verdict(.http(status: 500, body: Data())), .inconclusive)
        XCTAssertEqual(DeviceUnlink.verdict(.transport(URLError(.notConnectedToInternet))), .inconclusive)
        XCTAssertEqual(DeviceUnlink.verdict(.rateLimited(retryAfter: 1)), .inconclusive)
    }
}
