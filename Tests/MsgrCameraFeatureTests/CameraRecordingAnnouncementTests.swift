import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.4-IOS (AC7): the status line's live region announces Recording started, "10 seconds left" at 00:50 and
/// Recording stopped — the exact sequence and its trigger times, on the mocked recording clock. XCUITest cannot observe
/// VoiceOver announcements, so this is the declared proof; the timer itself is never read out every second.
@MainActor
final class CameraRecordingAnnouncementTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// A clip that runs to the limit: started at 0 s, the warning exactly when the clock reaches 50 s (not at 49 s),
    /// stopped at 60 s.
    func testAClipToTheLimitAnnouncesStartedTheWarningAtFiftySecondsAndStopped() async throws {
        let rig = try CameraRecordingRig(base: XCTUnwrap(base))
        await rig.openAndRecord()
        XCTAssertEqual(rig.announcements.lines, ["Recording started"])

        await rig.advance(seconds: 49, test: self)
        XCTAssertEqual(rig.announcements.lines, ["Recording started"], "warned before 00:50")
        await rig.advance(seconds: 1, test: self)
        XCTAssertEqual(rig.model.recordingElapsed, 50)
        XCTAssertEqual(rig.announcements.lines, ["Recording started", "10 seconds left"])

        await rig.advance(seconds: 9, test: self)
        let ticker = try XCTUnwrap(rig.model.recordingTask)
        rig.clock.elapse()
        await ticker.value
        await rig.model.recordingStopTask?.value

        XCTAssertEqual(rig.announcements.lines, ["Recording started", "10 seconds left", "Recording stopped"])
    }

    /// A clip stopped by a tap before 00:50 announces only started and stopped.
    func testAShortClipAnnouncesStartedAndStoppedOnly() async throws {
        let rig = try CameraRecordingRig(base: XCTUnwrap(base))
        await rig.openAndRecord()
        await rig.advance(seconds: 5, test: self)

        await rig.model.shutterTapped()

        XCTAssertEqual(rig.announcements.lines, ["Recording started", "Recording stopped"])
    }

    /// The pure rule: only 50 s warns.
    func testOnlyFiftySecondsWarns() {
        let warned = (0 ... CameraRecording.limitSeconds).filter {
            CameraPresenter.recordingAnnouncement(elapsed: $0) != nil
        }
        XCTAssertEqual(warned, [50])
        XCTAssertEqual(CameraPresenter.recordingAnnouncement(elapsed: 50), "10 seconds left")
    }
}
