import Foundation
import MsgrAPI
import MsgrCore
import XCTest

/// MSGR-2.9-IOS AC5: contact discovery over a real `MsgrClient` and per-route stubs of MSGR-2.3-SERVER's routes. Only
/// HMAC hashes leave; 2,500 unique numbers are exactly three requests (1,000 / 1,000 / 500), and the third waits out
/// the server's two-per-minute window on an injected clock instead of drawing a 429.
final class DiscoveryManagerTests: XCTestCase {
    private static let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")
    private static let pepperRoute = "GET /v1/discovery/pepper"
    private static let numbersRoute = "POST /v1/discovery/numbers"
    /// base64("test-pepper"): the server serves the pepper's UTF-8 bytes as base64.
    private static let pepper = #"{"pepper":"dGVzdC1wZXBwZXI="}"#
    /// base64(HMAC-SHA256(key "test-pepper", "+15555550100")), computed with Python's hmac and pasted in: the same
    /// function as msgr-server's `numberHash` (src/crypto/number-hash.ts).
    private static let vectorHash = "woLS2rSP+j1AOj28iEc9tnP9P5Ko/HofxG1xxb8x9pU="

    /// A clock the sleeper advances, so pacing is measured without waiting.
    private final class FakeTime: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_800_000_000)
        private var slept: [Duration] = []

        var now: Date {
            lock.withLock { current }
        }

        var sleeps: [Duration] {
            lock.withLock { slept }
        }

        func sleep(_ duration: Duration) {
            lock.withLock {
                slept.append(duration)
                current = current.addingTimeInterval(TimeInterval(duration.components.seconds)
                    + TimeInterval(duration.components.attoseconds) / 1e18)
            }
        }
    }

    /// 2,500 unique, valid US numbers (plus a duplicate of the first).
    private static func numbers(_ count: Int) throws -> [E164] {
        try (0 ..< count).map { index in try XCTUnwrap(E164("+1555\(String(format: "%07d", index))")) }
    }

    private static func hashes(_ request: URLRequest) throws -> [String] {
        let body = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: [String]])
        XCTAssertEqual(Set(json.keys), ["hashes"], "a request carried more than hashes")
        return try XCTUnwrap(json["hashes"])
    }

    func testTheNumberHashMatchesTheServersHMAC() throws {
        let number = try XCTUnwrap(E164("+15555550100"))
        XCTAssertEqual(DiscoveryManager.numberHash(number, pepper: Data("test-pepper".utf8)), Self.vectorHash)
    }

    func testTwentyFiveHundredNumbersAreThreePacedRequestsOfHashesOnly() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        let numbers = try Self.numbers(2500)
        let matchedNumber = numbers[1234]
        let matchedHash = DiscoveryManager.numberHash(matchedNumber, pepper: Data("test-pepper".utf8))
        server.on(Self.pepperRoute, .json(200, Self.pepper))
        server.on(Self.numbersRoute, .json(200, #"{"matches":[{"numberHash":"\#(matchedHash)","aci":"ACI-1"}]}"#))
        let time = FakeTime()
        let manager = DiscoveryManager(client: server.client, now: { time.now }, sleep: { time.sleep($0) })

        let outcome = try await manager.discover(numbers + [numbers[0]])

        XCTAssertEqual(server.requests(Self.pepperRoute).count, 1)
        let posts = server.requests(Self.numbersRoute)
        XCTAssertEqual(posts.count, 3, "2,500 numbers must be exactly three requests")
        let batches = try posts.map(Self.hashes)
        XCTAssertEqual(batches.map(\.count), [1000, 1000, 500])
        XCTAssertEqual(Set(batches.joined()).count, 2500, "the duplicate was sent twice")
        for request in posts {
            let body = try XCTUnwrap(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
            XCTAssertFalse(body.contains("+1555"), "a raw number left the device")
            XCTAssertFalse(body.contains("5550001234"))
        }
        for hash in batches.joined() {
            XCTAssertEqual(hash.count, 44)
            XCTAssertNotNil(Data(base64Encoded: hash).map { $0.count == 32 })
        }
        // Two requests fit the first window; the third waited (once) until the oldest left it.
        XCTAssertEqual(time.sleeps.count, 1)
        XCTAssertGreaterThanOrEqual(time.sleeps.first ?? .zero, .seconds(60))
        XCTAssertEqual(outcome.matches, [DiscoveryMatch(number: matchedNumber, numberHash: matchedHash, aci: "aci-1")])
        XCTAssertEqual(outcome.skipped, 0)
    }

    func testAnUnexpected429IsWaitedOutAndTheSameBatchRetried() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.pepperRoute, .json(200, Self.pepper))
        server.on(
            Self.numbersRoute,
            .json(429, #"{"retryAfter":7}"#),
            .json(200, #"{"matches":[]}"#)
        )
        let time = FakeTime()
        let manager = DiscoveryManager(client: server.client, now: { time.now }, sleep: { time.sleep($0) })

        let outcome = try await manager.discover(Self.numbers(3))

        let posts = server.requests(Self.numbersRoute)
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(try posts.map(Self.hashes)[0], try posts.map(Self.hashes)[1])
        XCTAssertEqual(time.sleeps, [.seconds(7)])
        XCTAssertEqual(outcome.matches, [])
    }

    func testTheDailyBudgetRefusalStopsTheRunInsteadOfWaitingADay() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.pepperRoute, .json(200, Self.pepper))
        server.on(Self.numbersRoute, .json(429, #"{"retryAfter":36000}"#))
        let time = FakeTime()
        let manager = DiscoveryManager(client: server.client, now: { time.now }, sleep: { time.sleep($0) })

        let two = try Self.numbers(2)
        do {
            _ = try await manager.discover(two)
            XCTFail("a day-long refusal was waited out")
        } catch {
            XCTAssertEqual(error, .rateLimited(retryAfter: 36000))
        }
        XCTAssertEqual(server.requests(Self.numbersRoute).count, 1)
        XCTAssertEqual(time.sleeps, [])
    }

    func testNoNumbersSendNothingAndAMalformedPepperUploadsNothing() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        let manager = DiscoveryManager(client: server.client)
        let none = try await manager.discover([])
        XCTAssertEqual(none, DiscoveryOutcome(matches: [], skipped: 0))
        XCTAssertTrue(server.requests.isEmpty)

        server.on(Self.pepperRoute, .json(200, #"{"pepper":"***"}"#))
        let one = try Self.numbers(1)
        do {
            _ = try await manager.discover(one)
            XCTFail("a malformed pepper was used")
        } catch {
            XCTAssertEqual(error, .malformedPepper)
        }
        XCTAssertTrue(server.requests(Self.numbersRoute).isEmpty)
    }

    func testARunSendsAtMostTheDailyBudget() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.pepperRoute, .json(200, Self.pepper))
        server.on(Self.numbersRoute, .json(200, #"{"matches":[]}"#))
        let time = FakeTime()
        let manager = DiscoveryManager(client: server.client, now: { time.now }, sleep: { time.sleep($0) })

        let outcome = try await manager.discover(Self.numbers(20005))

        XCTAssertEqual(try server.requests(Self.numbersRoute).map(Self.hashes).map(\.count).reduce(0, +), 20000)
        XCTAssertEqual(outcome.skipped, 5)
    }
}
