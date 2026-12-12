import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-32.8-IOS: the unlinked-credential rejection signal fires exactly when a request that carried the device
/// credential is answered 401 — never for an unauthenticated route, a 403, any other status or a transport error.
final class CredentialRejectionTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 2, password: "p")

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() {
            lock.withLock { value += 1 }
        }

        var count: Int {
            lock.withLock { value }
        }
    }

    private func makeServer(counter: Counter) -> RouteStubURLProtocol.Server {
        RouteStubURLProtocol.makeServer(
            credential: credential, credentialRejection: CredentialRejectionSignal { counter.increment() }
        )
    }

    func testA401OnADeviceAuthRouteFiresTheSignalOnceAndStillThrowsUnauthorized() async {
        let counter = Counter()
        let server = makeServer(counter: counter)
        server.on("GET /v1/messages", .json(401, #"{"code":"UNAUTHORIZED"}"#))

        do throws(MsgrAPIError) {
            _ = try await server.client.fetchMessages()
            XCTFail("a 401 must throw")
        } catch {
            XCTAssertEqual(error, .unauthorized)
        }

        XCTAssertEqual(counter.count, 1)
    }

    func testA401OnAnUnauthenticatedRouteNeverFires() async {
        let counter = Counter()
        let server = makeServer(counter: counter)
        server.on("POST /v1/registration/session", .json(401, "{}"))

        do throws(MsgrAPIError) {
            _ = try await server.client.createRegistrationSession(number: "+15550000000")
            XCTFail("a 401 must throw")
        } catch {
            XCTAssertEqual(error, .unauthorized)
        }

        XCTAssertEqual(counter.count, 0, "the request carried no device credential, so nothing was rejected")
    }

    func testAnAbsoluteUrlRequestWithoutAuthorizationNeverFires() async throws {
        let counter = Counter()
        let server = makeServer(counter: counter)
        server.on("PUT /upload", .json(401, "{}"))
        let url = try XCTUnwrap(URL(string: "https://\(server.host)/upload"))
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"

        do throws(MsgrAPIError) {
            _ = try await server.client.performRaw(request)
            XCTFail("a 401 must throw")
        } catch {
            XCTAssertEqual(error, .unauthorized)
        }

        XCTAssertEqual(counter.count, 0)
    }

    func testNothingButA401FiresIt() async {
        let counter = Counter()
        let server = makeServer(counter: counter)
        server.on("GET /v1/messages", .json(403, #"{"code":"NOT_PRIMARY"}"#))
        server.on("GET /v1/keys/count", .json(500, "{}"))
        server.on("GET /v1/devices", .transportFailure)
        server.on("DELETE /v1/accounts/push", .json(204, ""))

        _ = try? await server.client.fetchMessages()
        _ = try? await server.client.preKeyCount()
        _ = try? await server.client.listDevices()
        try? await server.client.clearPushToken()

        XCTAssertEqual(counter.count, 0, "403, 5xx, a transport error and a 2xx are not a rejected credential")
    }

    func testEachRejectedRequestFiresOnce() async {
        let counter = Counter()
        let server = makeServer(counter: counter)
        server.on("GET /v1/messages", .json(401, "{}"))
        server.on("GET /v1/keys/count", .json(401, "{}"))

        _ = try? await server.client.fetchMessages()
        _ = try? await server.client.preKeyCount()

        XCTAssertEqual(counter.count, 2)
    }

    func testAClientBuiltWithoutTheSignalIsUnchanged() async {
        let server = RouteStubURLProtocol.makeServer(credential: credential)
        server.on("GET /v1/messages", .json(401, "{}"))

        do throws(MsgrAPIError) {
            _ = try await server.client.fetchMessages()
            XCTFail("a 401 must throw")
        } catch {
            XCTAssertEqual(error, .unauthorized)
        }
    }
}
