import MsgrCore
import XCTest

/// The voice chip: the duration as m:ss and the speed cycling 1x → 1.5x → 2x → 1x.
final class VoicePlaybackTests: XCTestCase {
    func testDurationsReadAsMinutesAndSeconds() {
        XCTAssertEqual(VoiceDuration.text(milliseconds: 42000), "0:42")
        XCTAssertEqual(VoiceDuration.text(milliseconds: 41600), "0:42", "rounded to the nearest second")
        XCTAssertEqual(VoiceDuration.text(milliseconds: 0), "0:00")
        XCTAssertEqual(VoiceDuration.text(milliseconds: -5), "0:00")
        XCTAssertEqual(VoiceDuration.text(milliseconds: 65000), "1:05")
        XCTAssertEqual(VoiceDuration.text(milliseconds: 3_723_000), "1:02:03")
    }

    func testTheSpeedChipCycles() {
        XCTAssertEqual(PlaybackSpeed.normal.label, "1x")
        XCTAssertEqual(PlaybackSpeed.normal.next, .oneAndAHalf)
        XCTAssertEqual(PlaybackSpeed.oneAndAHalf.label, "1.5x")
        XCTAssertEqual(PlaybackSpeed.oneAndAHalf.next, .double)
        XCTAssertEqual(PlaybackSpeed.double.label, "2x")
        XCTAssertEqual(PlaybackSpeed.double.next, .normal)
        XCTAssertEqual(PlaybackSpeed.allCases.map(\.rate), [1, 1.5, 2])
    }
}
