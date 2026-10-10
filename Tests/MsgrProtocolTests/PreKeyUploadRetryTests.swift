import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// The upload's backoff (1 s, 2 s, 4 s … capped at 60 s) and the fatal 409 identity mismatch.
final class PreKeyUploadRetryTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testRetryableFailuresBackOffExponentiallyThenSucceed() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(
            ProtocolFixture.putKeys,
            RouteResponse(status: 500),
            RouteResponse(status: 503),
            .transportFailure,
            RouteResponse(status: 429),
            ProtocolFixture.accepted
        )
        let sleeper = RecordingSleeper()

        try await ProtocolFixture.manager(party, server, sleeper: sleeper).generateInitialBatch()

        XCTAssertEqual(sleeper.delays, [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        XCTAssertEqual(server.requests(ProtocolFixture.putKeys).count, 5)
        let bodies = server.requests(ProtocolFixture.putKeys).map(\.httpBody)
        XCTAssertEqual(Set(bodies).count, 1, "a retry must resend the same batch, not generate a new one")
        XCTAssertTrue(try party.store.preKeyState().initialUploadDone)
    }

    func testTheDelayIsCappedAt60Seconds() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, RouteResponse(status: 500))
        let sleeper = RecordingSleeper(cancelAfter: 70)

        do throws(PreKeyFailure) {
            try await ProtocolFixture.manager(party, server, sleeper: sleeper).generateInitialBatch()
            XCTFail("expected the cancelled backoff to end the run")
        } catch {
            XCTAssertEqual(error, .cancelled)
        }

        let delays = sleeper.delays
        XCTAssertEqual(delays.count, 70)
        XCTAssertEqual(Array(delays.prefix(7)), [1, 2, 4, 8, 16, 32, 60].map { Duration.seconds($0) })
        XCTAssertTrue(delays.dropFirst(6).allSatisfy { $0 == .seconds(60) })
        XCTAssertFalse(try party.store.preKeyState().initialUploadDone)
    }

    func testIdentityKeyMismatchIsFatalAfterOneAttempt() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.serverError(409, code: "IDENTITY_KEY_MISMATCH"))
        let sleeper = RecordingSleeper()

        do throws(PreKeyFailure) {
            try await ProtocolFixture.manager(party, server, sleeper: sleeper).generateInitialBatch()
            XCTFail("expected identityMismatch")
        } catch {
            XCTAssertEqual(error, .identityMismatch)
        }
        XCTAssertEqual(server.requests(ProtocolFixture.putKeys).count, 1)
        XCTAssertTrue(sleeper.delays.isEmpty)
        XCTAssertFalse(try party.store.preKeyState().initialUploadDone)
    }

    func testUnauthorizedIsNotRegistered() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, RouteResponse(status: 401))

        do throws(PreKeyFailure) {
            try await ProtocolFixture.manager(party, server).generateInitialBatch()
            XCTFail("expected notRegistered")
        } catch {
            XCTAssertEqual(error, .notRegistered)
        }
    }

    func testAValidationFailureIsRejectedWithoutRetrying() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.serverError(400, code: "VALIDATION_FAILED"))
        let sleeper = RecordingSleeper()

        do throws(PreKeyFailure) {
            try await ProtocolFixture.manager(party, server, sleeper: sleeper).generateInitialBatch()
            XCTFail("expected rejected")
        } catch {
            XCTAssertEqual(error, .rejected(status: 400))
        }
        XCTAssertTrue(sleeper.delays.isEmpty)
    }

    func testTheScheduleItself() {
        XCTAssertEqual(
            (1 ... 8).map { UploadBackoff.delay(afterFailures: $0) },
            [1, 2, 4, 8, 16, 32, 60, 60].map { Duration.seconds($0) }
        )
    }
}
