import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrStorage
import XCTest

/// MSGR-8.5-IOS AC1: the PushKit VoIP token (what `VoIPPushCoordinator` hands over from `didUpdate`) is `PUT
/// /accounts/push` with `platform: "apns-voip"` through the authenticated API, with the APNs token's bounded retry and
/// foreground re-send — confirmed separately from the APNs token. (It never reaches a log: MsgrAPI and MsgrAppShell
/// have no logging call; no_logging_in_api is proven red by scripts/lint-selftest.sh.)
@MainActor
final class VoIPTokenRegistrationTests: XCTestCase {
    private static let route = "PUT /v1/accounts/push"
    private static let token = Data([0xC0, 0xFF, 0xEE])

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

    func testAVoIPTokenIsPutToAccountsPushAsApnsVoIPAndATransientFailureIsRetried() async throws {
        let server = credentialServer()
        server.on(Self.route, RouteResponse(status: 503), RouteResponse(status: 204, body: Data()))
        let sleeper = RecordingSleeper()
        // Held: the upload task keeps only a weak reference to its model (as DeliveryHub's model is held).
        let delivery = model(server, sleeper: sleeper)

        let confirmed = await delivery.registerVoIPPushToken(Self.token).value

        XCTAssertTrue(confirmed)
        let requests = server.requests(Self.route)
        XCTAssertEqual(requests.count, 2)
        XCTAssertNotNil(requests.last?.value(forHTTPHeaderField: "Authorization"), "the existing authenticated API")
        let body = try XCTUnwrap(requests.last?.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertEqual(body, #"{"platform":"apns-voip","token":"c0ffee"}"#)
        XCTAssertEqual(sleeper.slept, [.seconds(1)])
    }

    func testTheVoIPRetryIsBoundedOnTheUploadSchedule() async {
        let server = credentialServer()
        server.on(Self.route, RouteResponse.transportFailure)
        let sleeper = RecordingSleeper()
        let delivery = model(server, sleeper: sleeper)

        let confirmed = await delivery.registerVoIPPushToken(Self.token).value

        XCTAssertFalse(confirmed)
        XCTAssertEqual(server.requests(Self.route).count, DeliveryModel.pushTokenAttempts)
        XCTAssertEqual(sleeper.slept, [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
    }

    func testAnUnconfirmedVoIPTokenIsSentAgainOnTheNextForegroundAndAConfirmedOneIsNot() async {
        let server = credentialServer()
        server.on(Self.route, RouteResponse.transportFailure, RouteResponse(status: 204, body: Data()))
        let delivery = model(server, sleeper: RecordingSleeper(fails: true))

        let first = await delivery.registerVoIPPushToken(Self.token).value
        XCTAssertFalse(first)

        delivery.foreground()
        let resent = await delivery.pendingVoIPUpload?.value
        XCTAssertEqual(resent, true)
        XCTAssertEqual(server.requests(Self.route).count, 2)

        delivery.background()
        delivery.foreground()
        XCTAssertNil(delivery.pendingVoIPUpload, "a confirmed VoIP token was sent again")
        XCTAssertEqual(server.requests(Self.route).count, 2)
    }

    /// The two tokens are confirmed separately: the APNs token's success never marks the VoIP token sent.
    func testTheAPNsAndVoIPTokensAreConfirmedSeparately() async {
        let server = credentialServer()
        server.on(Self.route, RouteResponse(status: 204, body: Data()))
        let delivery = model(server, sleeper: RecordingSleeper(fails: true))
        delivery.voipToken = Self.token

        let apns = await delivery.registerPushToken(Data([0x01])).value
        XCTAssertTrue(apns)
        XCTAssertNil(delivery.confirmedVoIPToken, "the APNs confirmation confirmed the VoIP token")

        delivery.foreground()
        let voip = await delivery.pendingVoIPUpload?.value
        XCTAssertEqual(voip, true)
        let bodies = server.requests(Self.route).compactMap { request in
            request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        }
        XCTAssertEqual(bodies, [
            #"{"alertNotifications":true,"platform":"apns","token":"01"}"#,
            #"{"platform":"apns-voip","token":"c0ffee"}"#,
        ])
    }
}
