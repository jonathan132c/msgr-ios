import Foundation
import MsgrAPI
import XCTest

final class MsgrAPIErrorMappingTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    /// Sends one device-auth request against a stub answering `response` and returns the thrown error.
    private func error(for response: StubResponse) async -> MsgrAPIError? {
        let (client, _) = StubURLProtocol.makeClient(responding: response, credential: credential)
        do throws(MsgrAPIError) {
            try await client.sendMessages(to: "B", batch: OutgoingMessageBatch(timestamp: 1, messages: []))
            return nil
        } catch {
            return error
        }
    }

    func testUnauthorized401() async {
        let error = await error(for: StubResponse(status: 401))
        XCTAssertEqual(error, .unauthorized)
    }

    func testLocked423CarriesTimeRemaining() async {
        let error = await error(for: StubResponse(status: 423, body: Data(#"{"timeRemaining": 5}"#.utf8)))
        XCTAssertEqual(error, .locked(timeRemaining: 5))
    }

    func testMismatchedDevices409CarriesBothLists() async {
        let error = await error(for: StubResponse(
            status: 409,
            body: Data(#"{"missingDevices":[2],"extraDevices":[]}"#.utf8)
        ))
        XCTAssertEqual(error, .mismatchedDevices(MismatchedDevices(missingDevices: [2], extraDevices: [])))
    }

    func testStaleDevices410CarriesTheStaleList() async {
        let error = await error(for: StubResponse(status: 410, body: Data(#"{"staleDevices":[1]}"#.utf8)))
        XCTAssertEqual(error, .staleDevices(StaleDevices(staleDevices: [1])))
    }

    func testRateLimited429WithoutADelay() async {
        let error = await error(for: StubResponse(status: 429))
        XCTAssertEqual(error, .rateLimited(retryAfter: nil))
    }

    func testRateLimited429TakesRetryAfterFromTheBody() async {
        let error = await error(for: StubResponse(status: 429, body: Data(#"{"retryAfter": 60}"#.utf8)))
        XCTAssertEqual(error, .rateLimited(retryAfter: 60))
    }

    func testRateLimited429FallsBackToTheRetryAfterHeader() async {
        let error = await error(for: StubResponse(status: 429, headers: ["Retry-After": "30"]))
        XCTAssertEqual(error, .rateLimited(retryAfter: 30))
    }

    func testPayloadStatusWithAnOffContractBodyFallsBackToHTTP() async {
        // 409 on the username routes means "no free discriminator" and carries no device lists.
        let body = Data(#"{"error":{"code":"conflict"}}"#.utf8)
        let error = await error(for: StubResponse(status: 409, body: body))
        XCTAssertEqual(error, .http(status: 409, body: body))
    }

    func testOtherStatusIsHTTPWithItsBody() async {
        let body = Data("boom".utf8)
        let error = await error(for: StubResponse(status: 500, body: body))
        XCTAssertEqual(error, .http(status: 500, body: body))
    }

    func testUndecodableSuccessBodyIsNamed() async {
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data("not json".utf8)),
            credential: credential
        )
        do throws(MsgrAPIError) {
            _ = try await client.preKeyCount()
            XCTFail("expected undecodableResponse")
        } catch {
            XCTAssertEqual(error, .undecodableResponse(status: 200))
        }
    }

    func testUsernameLookup404IsNil() async throws {
        let (client, _) = StubURLProtocol.makeClient(responding: StubResponse(status: 404), credential: credential)
        let aci = try await client.lookupUsername(hash: "abc")
        XCTAssertNil(aci)
    }

    // MARK: Server error codes (MSGR-4.4-IOS: PUT /keys answers 409 for two different reasons)

    /// Uploads an empty prekey batch against a stub answering `response` and returns the thrown error.
    private func uploadError(for response: StubResponse) async -> MsgrAPIError? {
        let (client, _) = StubURLProtocol.makeClient(responding: response, credential: credential)
        let key = SignedPreKey(keyId: 1, publicKey: Data([5]), signature: Data([1]))
        do throws(MsgrAPIError) {
            try await client.uploadPreKeys(PreKeyUpload(
                identityKey: Data([5]),
                signedPreKey: key,
                pqLastResortPreKey: key,
                oneTimePreKeys: [],
                pqOneTimePreKeys: []
            ))
            return nil
        } catch {
            return error
        }
    }

    func testServerErrorCodeNamesAnIdentityKeyMismatch409() async {
        let body = Data(#"{"error":{"code":"IDENTITY_KEY_MISMATCH","message":"m","requestId":"r"}}"#.utf8)
        let error = await uploadError(for: StubResponse(status: 409, body: body))
        XCTAssertEqual(error, .http(status: 409, body: body))
        XCTAssertEqual(error?.serverErrorCode, "IDENTITY_KEY_MISMATCH")
    }

    func testServerErrorCodeNamesAPrekeyPoolFull409() async {
        let body = Data(#"{"error":{"code":"PREKEY_POOL_FULL","message":"m","requestId":"r"}}"#.utf8)
        let error = await uploadError(for: StubResponse(status: 409, body: body))
        XCTAssertEqual(error?.serverErrorCode, "PREKEY_POOL_FULL")
    }

    func testServerErrorCodeIsNilWithoutTheEnvelope() async {
        let notEnvelope = await uploadError(for: StubResponse(status: 409, body: Data("boom".utf8)))
        XCTAssertNil(notEnvelope?.serverErrorCode)
        XCTAssertNil(MsgrAPIError.unauthorized.serverErrorCode)
        XCTAssertNil(MsgrAPIError.http(status: 500, body: Data(#"{"error":{}}"#.utf8)).serverErrorCode)
    }
}
