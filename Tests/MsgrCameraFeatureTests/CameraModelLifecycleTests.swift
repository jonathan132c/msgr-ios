import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.2-IOS: closing the sheet while `open()` is still waiting (on the permission prompt or on the lens query)
/// never leaves the session running with no camera on screen.
@MainActor
final class CameraModelLifecycleTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// Close lands while the lens query is pending: the open must not configure (start) the session afterwards.
    func testACloseDuringTheLensQueryLeavesNoSessionRunning() async throws {
        let gate = ManualSleeper()
        let capture = RecordingCapture(lensGate: gate)
        let model = try CameraModel(
            capture: capture,
            authorization: StubAuthorization(.authorized),
            settings: nil,
            store: CameraCaptureStore(base: XCTUnwrap(base))
        )
        let opening = Task { await model.open() }
        await waitUntilWaiting(gate)

        await model.close()
        gate.elapse()
        await opening.value

        XCTAssertFalse(
            Self.leftRunning(capture.calls),
            "the session was started after the sheet closed: \(capture.calls)"
        )
    }

    /// Close lands while the first permission prompt is up: a later grant must not configure the session.
    func testACloseDuringThePermissionPromptLeavesNoSessionRunning() async throws {
        let authorization = GatedAuthorization()
        let capture = RecordingCapture()
        let model = try CameraModel(
            capture: capture,
            authorization: authorization,
            settings: nil,
            store: CameraCaptureStore(base: XCTUnwrap(base))
        )
        let opening = Task { await model.open() }
        await waitUntilWaiting(authorization.gate)

        await model.close()
        authorization.gate.elapse()
        await opening.value

        XCTAssertFalse(
            Self.leftRunning(capture.calls),
            "the session was started after the sheet closed: \(capture.calls)"
        )
    }

    /// A session is left running when its last configure is not followed by a stop.
    private static func leftRunning(_ calls: [RecordingCapture.Call]) -> Bool {
        guard let configured = calls.lastIndex(where: {
            if case .configure = $0 {
                true
            } else {
                false
            }
        }) else {
            return false
        }
        return !calls[configured...].contains(.stop)
    }

    private func waitUntilWaiting(_ gate: ManualSleeper) async {
        let arrived = expectation(description: "open() is waiting")
        Task {
            await gate.untilSleeping()
            arrived.fulfill()
        }
        await fulfillment(of: [arrived], timeout: 5)
    }
}
