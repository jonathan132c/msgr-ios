import AVFoundation
import XCTest

/// MSGR-11.260-IOS: the clip fixture's wait for its writer input can no longer hang a test. A writer that failed ends
/// the wait with its own error at once, a writer that stays `.writing` with an input that never frees up ends it at the
/// deadline with a different error, and an input that is ready returns without waiting.
final class CameraClipFixtureTests: XCTestCase {
    private struct WriterBroke: Error {}

    func testAFailedWriterThrowsItsErrorAtOnceInsteadOfWaiting() async throws {
        let started = ContinuousClock.now

        do {
            try await CameraClipFixture.waitUntilReady(
                isReady: { false }, status: { .failed }, error: { WriterBroke() }
            )
            XCTFail("a failed writer returned as if its input were ready")
        } catch let CameraClipFixture.Failure.writerFailed(description) {
            XCTAssertTrue(description.contains("WriterBroke"), "the writer's error was lost: \(description)")
        }

        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1), "a failed writer was waited on")
    }

    func testAWriterStuckWritingThrowsWhenTheDeadlinePasses() async {
        do {
            try await CameraClipFixture.waitUntilReady(
                isReady: { false }, status: { .writing }, error: { nil },
                deadline: .now + .milliseconds(50)
            )
            XCTFail("an input that never became ready returned")
        } catch CameraClipFixture.Failure.inputNeverReady {
            // The deadline, not a writer failure: the two stay distinct.
        } catch {
            XCTFail("a stuck writer threw \(error), not inputNeverReady")
        }
    }

    func testAReadyInputReturnsAtOnceEvenPastTheDeadline() async throws {
        try await CameraClipFixture.waitUntilReady(
            isReady: { true }, status: { .writing }, error: { nil }, deadline: .now - .seconds(1)
        )
    }

    func testTheBudgetIsBoundedAndNamed() {
        XCTAssertEqual(CameraClipFixture.readyBudget, .seconds(10))
    }
}
