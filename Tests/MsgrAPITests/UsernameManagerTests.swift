import CryptoKit
import Foundation
import MsgrAPI
import MsgrCore
import XCTest

/// MSGR-4.9-IOS: `UsernameManager` over a real `MsgrClient` against per-route stubs of MSGR-2.1-SERVER's username
/// routes. Every assertion reads the requests the stub recorded before answering, so nothing waits on a timer.
final class UsernameManagerTests: XCTestCase {
    private static let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")
    private static let reserveRoute = "PUT /v1/accounts/username/reserve"
    private static let confirmRoute = "PUT /v1/accounts/username/confirm"

    /// sha256("rowan.42") as lowercase hex, computed once with `printf 'rowan.42' | shasum -a 256` and pasted in.
    private static let rowan42Digest = "d3e787bc27943e4fbb40b9a5360b1fc182c9d455747cb6dc7f443fbadc096db8"

    private static func reserved(_ username: String, token: String) -> RouteResponse {
        .json(200, #"{"username":"\#(username)","reservationToken":"\#(token)"}"#)
    }

    private static func serverError(_ status: Int, _ code: String) -> RouteResponse {
        .json(status, #"{"error":{"code":"\#(code)","message":"m","requestId":"r"}}"#)
    }

    private static func body(_ request: URLRequest?) -> String? {
        request?.httpBody.flatMap { String(data: $0, encoding: .utf8) }
    }

    private func manager(_ server: RouteStubURLProtocol.Server) -> UsernameManager {
        UsernameManager(client: server.client)
    }

    // MARK: - AC1

    func testReservingRowanSendsTheFoldedNicknameAndConfirmingSendsTheToken() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.reserveRoute, Self.reserved("rowan.42", token: "t"))
        server.on(Self.confirmRoute, RouteResponse(status: 204, body: Data()))
        let nickname = try XCTUnwrap(Nickname("Rowan"))

        let reservation = try await manager(server).reserve(nickname)

        let reserve = try XCTUnwrap(server.requests(Self.reserveRoute).first)
        XCTAssertEqual(Self.body(reserve), #"{"nickname":"rowan"}"#)
        XCTAssertEqual(reserve.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        XCTAssertEqual(reservation.username.nickname.value, "rowan")
        XCTAssertEqual(reservation.username.suffix, ".42")
        XCTAssertEqual(reservation.reservationToken, "t")

        let confirmed = try await manager(server).confirm(reservation)

        XCTAssertEqual(confirmed.value, "rowan.42")
        let confirm = try XCTUnwrap(server.requests(Self.confirmRoute).first)
        XCTAssertEqual(Self.body(confirm), #"{"reservationToken":"t"}"#)
        XCTAssertEqual(server.requests.count, 2)
    }

    func testAReserveAnswerForAnotherNicknameIsMalformed() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.reserveRoute, Self.reserved("someone.42", token: "t"))

        do {
            _ = try await manager(server).reserve(XCTUnwrap(Nickname("rowan")))
            XCTFail("a reservation for a different nickname was accepted")
        } catch {
            XCTAssertEqual(error as? UsernameFailure, .malformedResponse)
        }
    }

    // MARK: - AC3

    func testAnExpiredReservationIsReReservedOnceAndTheFreshUsernameIsReturned() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.reserveRoute, Self.reserved("rowan.42", token: "t1"), Self.reserved("rowan.43", token: "t2"))
        server.on(
            Self.confirmRoute,
            Self.serverError(410, "RESERVATION_EXPIRED"),
            RouteResponse(status: 204, body: Data())
        )
        let manager = manager(server)
        let reservation = try await manager.reserve(XCTUnwrap(Nickname("rowan")))

        let confirmed = try await manager.confirm(reservation)

        XCTAssertEqual(confirmed.value, "rowan.43")
        let reserves = server.requests(Self.reserveRoute)
        let confirms = server.requests(Self.confirmRoute)
        XCTAssertEqual(reserves.count, 2, "exactly two reserve calls")
        XCTAssertEqual(confirms.count, 2, "exactly two confirm calls")
        XCTAssertEqual(Self.body(reserves.last), #"{"nickname":"rowan"}"#, "the retry reserves the same nickname")
        XCTAssertEqual(Self.body(confirms.first), #"{"reservationToken":"t1"}"#)
        XCTAssertEqual(Self.body(confirms.last), #"{"reservationToken":"t2"}"#)
    }

    func testASecondExpiryIsReportedAfterExactlyOneRetry() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.reserveRoute, Self.reserved("rowan.42", token: "t1"), Self.reserved("rowan.43", token: "t2"))
        server.on(Self.confirmRoute, Self.serverError(410, "RESERVATION_EXPIRED"))
        let manager = manager(server)
        let reservation = try await manager.reserve(XCTUnwrap(Nickname("rowan")))

        do {
            _ = try await manager.confirm(reservation)
            XCTFail("a second 410 was not reported")
        } catch {
            XCTAssertEqual(error, .reservationExpired)
        }
        XCTAssertEqual(server.requests(Self.reserveRoute).count, 2)
        XCTAssertEqual(server.requests(Self.confirmRoute).count, 2)
    }

    // MARK: - Error mapping

    func testA422IsNameNotAllowed() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.reserveRoute, Self.serverError(422, "NICKNAME_RESERVED"))

        do {
            _ = try await manager(server).reserve(XCTUnwrap(Nickname("admin")))
            XCTFail("a 422 was not reported")
        } catch {
            XCTAssertEqual(error as? UsernameFailure, .nameNotAllowed)
        }
    }

    func testA409IsNoFreeDiscriminator() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.reserveRoute, Self.serverError(409, "DISCRIMINATORS_EXHAUSTED"))

        do {
            _ = try await manager(server).reserve(XCTUnwrap(Nickname("rowan")))
            XCTFail("a 409 was not reported")
        } catch {
            XCTAssertEqual(error as? UsernameFailure, .noFreeDiscriminator)
        }
    }

    func testAnyOtherFailureIsTheRequestError() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on(Self.reserveRoute, Self.serverError(503, "UNAVAILABLE"))

        do {
            _ = try await manager(server).reserve(XCTUnwrap(Nickname("rowan")))
            XCTFail("a 503 was not reported")
        } catch {
            guard case .request(.http(status: 503, body: _)) = error as? UsernameFailure else {
                return XCTFail("a 503 mapped to \(error)")
            }
        }
    }

    // MARK: - Delete

    func testDeleteSendsABodylessDelete() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("DELETE /v1/accounts/username", RouteResponse(status: 204, body: Data()))

        try await manager(server).delete()

        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path(), "/v1/accounts/username")
        XCTAssertTrue(request.httpBody?.isEmpty ?? true, "DELETE carried a body")
    }

    // MARK: - AC4

    func testLookingUpRowan42RequestsTheLowercaseHexSha256OfTheName() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        let path = "/v1/accounts/username/" + Self.rowan42Digest
        server.on("GET " + path, .json(200, #"{"aci":"8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d"}"#))
        let username = try XCTUnwrap(Username("rowan.42"))

        let aci = try await manager(server).lookup(username)

        XCTAssertEqual(aci, "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d")
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path(), path)
        XCTAssertFalse(request.url?.absoluteString.contains("rowan") ?? true, "the name reached the URL")
        let independent = SHA256.hash(data: Data("rowan.42".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(UsernameManager.lookupHash(username), independent)
        XCTAssertEqual(UsernameManager.lookupHash(username), Self.rowan42Digest)
        XCTAssertEqual(Self.rowan42Digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression)?.isEmpty, false)
    }

    func testAnUnknownUsernameLooksUpAsNil() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("GET /v1/accounts/username/" + Self.rowan42Digest, Self.serverError(404, "NOT_FOUND"))

        let aci = try await manager(server).lookup(XCTUnwrap(Username("Rowan.42")))

        XCTAssertNil(aci)
        XCTAssertEqual(server.requests.count, 1)
    }

    func testAReservationNeverPrintsItsToken() throws {
        let reservation = try UsernameReservation(username: XCTUnwrap(Username("rowan.42")), reservationToken: "secret")
        XCTAssertFalse("\(reservation)".contains("secret"))
        XCTAssertFalse(String(reflecting: reservation).contains("secret"))
        XCTAssertFalse("\(reservation)".contains("rowan"))
    }
}
