import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrStorage
import XCTest

/// MSGR-2.9-IOS AC7: a transient APNs-token upload failure is retried through the authenticated API with a bounded
/// backoff, a token the server never confirmed is re-sent on the next foreground, and a permanent refusal is not
/// hammered. (The token never reaches a log: MsgrAPI and MsgrAppShell have no logging call — SwiftLint's
/// no_logging_in_api, proven red by scripts/lint-selftest.sh.)
@MainActor
final class PushTokenRetryTests: XCTestCase {
    private static let route = "PUT /v1/accounts/push"
    private static let token = Data([0xAB, 0xCD, 0x01])

    private func model(_ server: RouteStubURLProtocol.Server, sleeper: RecordingSleeper) -> DeliveryModel {
        DeliveryModel(
            client: server.client,
            makeParts: { _ in throw MsgrStorageError.couldNotOpenDatabase },
            notifier: nil,
            sleep: sleeper.sleeper
        )
    }

    private func credentialServer() -> RouteStubURLProtocol.Server {
        RouteStubURLProtocol.makeServer(credential: DeviceCredential(aci: "a", deviceId: 1, password: "p"))
    }

    func testA503IsRetriedOnceAndThenSucceeds() async throws {
        let server = credentialServer()
        server.on(Self.route, RouteResponse(status: 503), RouteResponse(status: 204, body: Data()))
        let sleeper = RecordingSleeper()

        let confirmed = await model(server, sleeper: sleeper).uploadPushToken(Self.token)

        XCTAssertTrue(confirmed)
        let requests = server.requests(Self.route)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.httpBody, requests.last?.httpBody, "the same token is retried")
        XCTAssertNotNil(requests.last?.value(forHTTPHeaderField: "Authorization"), "the existing authenticated API")
        let body = try XCTUnwrap(requests.last?.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertEqual(body, #"{"alertNotifications":true,"platform":"apns","token":"abcd01"}"#)
        XCTAssertEqual(sleeper.slept, [.seconds(1)])
    }

    func testTheRetryIsBoundedOnTheUploadSchedule() async {
        let server = credentialServer()
        server.on(Self.route, RouteResponse.transportFailure)
        let sleeper = RecordingSleeper()

        let confirmed = await model(server, sleeper: sleeper).uploadPushToken(Self.token)

        XCTAssertFalse(confirmed)
        XCTAssertEqual(server.requests(Self.route).count, DeliveryModel.pushTokenAttempts)
        XCTAssertEqual(sleeper.slept, [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
    }

    func testAPermanentRefusalIsNotRetried() async {
        let server = credentialServer()
        server.on(Self.route, RouteResponse(status: 401))
        let sleeper = RecordingSleeper()

        let confirmed = await model(server, sleeper: sleeper).uploadPushToken(Self.token)

        XCTAssertFalse(confirmed)
        XCTAssertEqual(server.requests(Self.route).count, 1)
        XCTAssertEqual(sleeper.slept, [])
    }

    func testAnOlderServerCanKeepRegisteringTheSilentToken() async throws {
        let server = credentialServer()
        server.on(Self.route, RouteResponse(status: 400), RouteResponse(status: 204, body: Data()))
        let confirmed = await model(server, sleeper: RecordingSleeper()).uploadPushToken(Self.token)
        XCTAssertTrue(confirmed)
        let requests = server.requests(Self.route)
        XCTAssertEqual(requests.count, 2)
        let first = try XCTUnwrap(requests.first?.httpBody)
        let last = try XCTUnwrap(requests.last?.httpBody)
        XCTAssertEqual(
            String(data: first, encoding: .utf8),
            #"{"alertNotifications":true,"platform":"apns","token":"abcd01"}"#
        )
        XCTAssertEqual(String(data: last, encoding: .utf8), #"{"platform":"apns","token":"abcd01"}"#)
    }

    func testAnUnconfirmedTokenIsSentAgainOnTheNextForegroundAndAConfirmedOneIsNot() async {
        let server = credentialServer()
        server.on(Self.route, RouteResponse.transportFailure, RouteResponse(status: 204, body: Data()))
        let delivery = model(server, sleeper: RecordingSleeper(fails: true))

        let first = await delivery.registerPushToken(Self.token).value
        XCTAssertFalse(first)
        XCTAssertEqual(server.requests(Self.route).count, 1)

        delivery.foreground()
        let resent = await delivery.pendingPushUpload?.value
        XCTAssertEqual(resent, true)
        XCTAssertEqual(server.requests(Self.route).count, 2)

        delivery.background()
        delivery.foreground()
        XCTAssertNil(delivery.pendingPushUpload, "a confirmed token was sent again")
        XCTAssertEqual(server.requests(Self.route).count, 2)
    }

    func testTransientMeansNoResponseRateLimitedOr5xx() {
        XCTAssertTrue(DeliveryModel.isTransient(.transport(URLError(.timedOut))))
        XCTAssertTrue(DeliveryModel.isTransient(.rateLimited(retryAfter: nil)))
        XCTAssertTrue(DeliveryModel.isTransient(.http(status: 502, body: Data())))
        XCTAssertFalse(DeliveryModel.isTransient(.unauthorized))
        XCTAssertFalse(DeliveryModel.isTransient(.http(status: 400, body: Data())))
    }
}
