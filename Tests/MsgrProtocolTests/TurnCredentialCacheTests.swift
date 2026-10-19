import Foundation
import MsgrAPI
@testable import MsgrProtocol
import XCTest

/// MSGR-8.3-IOS AC-c: TURN credentials are reused until `ttl − 60 s` after they were fetched, on an injected clock.
final class TurnCredentialCacheTests: XCTestCase {
    private struct Rig {
        let cache: TurnCredentialCache
        let server: RouteStubURLProtocol.Server
        let clock: TestClock
    }

    private func rig() -> Rig {
        let server = RouteStubURLProtocol.makeServer(credential: DeviceCredential(aci: "a", deviceId: 1, password: "p"))
        server.on(CallFixture.turnRoute, .json(200, CallFixture.turnJSON))
        let clock = TestClock()
        let cache = TurnCredentialCache(client: server.client, clock: PreKeyClock { clock.now })
        return Rig(cache: cache, server: server, clock: clock)
    }

    func testCredentialsAreReusedAtTPlus3500AndRefetchedAtTPlus3541() async throws {
        let rig = rig()
        let cache = rig.cache
        let server = rig.server
        let clock = rig.clock

        let first = try await cache.credentials()
        XCTAssertEqual(first.ttl, 3600)
        XCTAssertEqual(first.uris, CallFixture.turnURIs)
        clock.advance(seconds: 3500)
        _ = try await cache.credentials()
        XCTAssertEqual(server.requests(CallFixture.turnRoute).count, 1, "T + 3500 s must reuse")

        clock.advance(seconds: 41)
        _ = try await cache.credentials()
        XCTAssertEqual(server.requests(CallFixture.turnRoute).count, 2, "T + 3541 s must fetch again")
    }

    func testTheBoundaryIsTtlMinusSixtySeconds() async throws {
        let rig = rig()
        let cache = rig.cache
        let server = rig.server
        let clock = rig.clock
        _ = try await cache.credentials()

        clock.advance(seconds: 3539)
        _ = try await cache.credentials()
        XCTAssertEqual(server.requests(CallFixture.turnRoute).count, 1, "T + 3539 s is inside the window")
        clock.advance(seconds: 1)
        _ = try await cache.credentials()
        XCTAssertEqual(server.requests(CallFixture.turnRoute).count, 2, "T + 3540 s = ttl − 60 s refetches")
    }

    func testAFailedFetchIsNotCached() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: DeviceCredential(aci: "a", deviceId: 1, password: "p"))
        server.on(CallFixture.turnRoute, RouteResponse(status: 503), .json(200, CallFixture.turnJSON))
        let cache = TurnCredentialCache(client: server.client)

        do {
            _ = try await cache.credentials()
            XCTFail("a 503 produced credentials")
        } catch {
            XCTAssertEqual(error, .network)
        }
        let credentials = try await cache.credentials()

        XCTAssertEqual(credentials.uris, CallFixture.turnURIs)
        XCTAssertEqual(server.requests(CallFixture.turnRoute).count, 2)
    }
}
