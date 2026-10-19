import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-11.37-IOS (the MSGR-7.3-IOS review's nit 3): the own-device fan-out's `GET /devices` read. A FAILED read is
/// not retried on every send but only after `ownDevicesFailureRetryInterval` (on the injected clock); the 409 / 410
/// path's forced refresh ignores that backoff; and overlapping sends share the one read in flight.
final class SentSyncDeviceListTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let getDevices = "GET /v1/devices"

    private static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    func testAFailedDeviceListIsNotReReadUntilTheBackoffHasPassed() async throws {
        let clock = TestClock()
        let phone = try MessagingFixture.party("phone", in: XCTUnwrap(directory), clock: PreKeyClock { clock.now })
        phone.server.on(Self.getDevices, .json(500, "{}"), Self.devices([1, 2]))

        let first = await phone.sender.otherOwnDevices(forceRefresh: false)
        clock.advance(seconds: MessageSender.ownDevicesFailureRetryInterval - 1)
        let second = await phone.sender.otherOwnDevices(forceRefresh: false)

        XCTAssertEqual(first, [])
        XCTAssertEqual(second, [], "the last known list stands while the read is failing")
        XCTAssertEqual(
            phone.server.requests(Self.getDevices).count,
            1,
            "a send inside the backoff re-read a failing GET /devices"
        )

        clock.advance(seconds: 1)
        let third = await phone.sender.otherOwnDevices(forceRefresh: false)

        XCTAssertEqual(third, [2], "the read was not retried once the backoff passed")
        XCTAssertEqual(phone.server.requests(Self.getDevices).count, 2)
    }

    func testAForcedRefreshIgnoresTheFailureBackoff() async throws {
        let clock = TestClock()
        let phone = try MessagingFixture.party("phone", in: XCTUnwrap(directory), clock: PreKeyClock { clock.now })
        phone.server.on(Self.getDevices, .transportFailure, Self.devices([1, 2]))
        _ = await phone.sender.otherOwnDevices(forceRefresh: false)

        let forced = await phone.sender.otherOwnDevices(forceRefresh: true)

        XCTAssertEqual(forced, [2], "the 409 path did not re-read GET /devices")
        XCTAssertEqual(phone.server.requests(Self.getDevices).count, 2)
        // The success cleared the backoff and is cached as usual.
        let cached = await phone.sender.otherOwnDevices(forceRefresh: false)
        XCTAssertEqual(cached, [2])
        XCTAssertEqual(phone.server.requests(Self.getDevices).count, 2)
    }

    func testOverlappingSendsShareOneDeviceListRead() async throws {
        let phone = try MessagingFixture.party("phone", in: XCTUnwrap(directory))
        phone.server.on(Self.getDevices, Self.devices([1, 2]))
        let arrived = expectation(description: "the first GET /devices is held")
        phone.server.hold(Self.getDevices) { arrived.fulfill() }
        let sender = phone.sender

        let first = Task { await sender.otherOwnDevices(forceRefresh: false) }
        await fulfillment(of: [arrived], timeout: 10)
        let joined = expectation(description: "the second caller joined the read in flight")
        await sender.observeOwnDevicesJoins { joined.fulfill() }
        let second = Task { await sender.otherOwnDevices(forceRefresh: false) }
        await fulfillment(of: [joined], timeout: 10)
        phone.server.release(Self.getDevices)

        let firstDevices = await first.value
        let secondDevices = await second.value
        XCTAssertEqual(firstDevices, [2])
        XCTAssertEqual(secondDevices, [2])
        XCTAssertEqual(phone.server.requests(Self.getDevices).count, 1, "overlapping sends each read GET /devices")
    }
}
