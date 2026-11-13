@testable import MsgrAppShell
import XCTest

/// The shared audio session as the cues see it: its category, changed by "other components" in the test the way
/// voice-message playback, the recorder and calls change the real one, plus whether it accepts a category change.
@MainActor
private final class FakeAudioSession {
    enum Category: Equatable {
        case soloAmbient, ambient, playback, playAndRecord, record
    }

    var category: Category = .soloAmbient
    var refusesChanges = false
    private(set) var setCalls = 0

    var cueSession: MessageCueSession {
        MessageCueSession(
            isCapturing: { [self] in category == .playAndRecord || category == .record },
            isAmbient: { [self] in category == .ambient },
            setAmbient: { [self] in
                setCalls += 1
                guard !refusesChanges else { return false }
                category = .ambient
                return true
            }
        )
    }
}

/// MSGR-20.8-IOS AC4: every in-app cue starts under `.ambient`, confirmed at the moment of each play — not only at
/// init — because other components change the shared session and never put it back. Red against the pre-fix
/// `MessageSounds`, which set `.ambient` once in `init` and played whatever category the session held afterwards.
/// A capture category (a call or voice playback's `.playAndRecord`, the recorder's `.record`) is never overwritten:
/// the cue stays silent then (`testACueDuringACallOrARecordingStaysSilentAndLeavesTheCategoryAlone`).
@MainActor
final class MessageCueSessionTests: XCTestCase {
    func testEveryCueStartsUnderAmbientEvenAfterAnotherComponentChangedTheCategory() {
        let audio = FakeAudioSession()
        let session = audio.cueSession
        var categoriesAtStart: [FakeAudioSession.Category] = []
        let cue = { categoriesAtStart.append(audio.category) }

        session.play(cue)
        audio.category = .playback // another component played audio and left its category
        session.play(cue)
        audio.category = .soloAmbient // the session was reset to its default
        session.play(cue)

        XCTAssertEqual(categoriesAtStart, [.ambient, .ambient, .ambient])
        XCTAssertEqual(audio.setCalls, 3)
    }

    /// Once the capture category gave way to a playback one, the next cue plays under `.ambient` again.
    func testACueAfterTheCaptureEndedPlaysUnderAmbientAgain() {
        let audio = FakeAudioSession()
        var categoriesAtStart: [FakeAudioSession.Category] = []
        let cue = { categoriesAtStart.append(audio.category) }

        audio.category = .playAndRecord
        audio.cueSession.play(cue)
        audio.category = .playback
        audio.cueSession.play(cue)

        XCTAssertEqual(categoriesAtStart, [.ambient])
        XCTAssertEqual(audio.setCalls, 1)
    }

    func testAnAlreadyAmbientSessionIsConfirmedWithoutBeingSetAgain() {
        let audio = FakeAudioSession()
        audio.category = .ambient
        var starts = 0

        audio.cueSession.play { starts += 1 }
        audio.cueSession.play { starts += 1 }

        XCTAssertEqual(starts, 2)
        XCTAssertEqual(audio.setCalls, 0)
    }

    func testACueStaysSilentWhenTheSessionCannotBePutInAmbient() {
        let audio = FakeAudioSession()
        audio.category = .playback
        audio.refusesChanges = true
        var starts = 0

        audio.cueSession.play { starts += 1 }

        XCTAssertEqual(starts, 0, "a cue never plays under a non-ambient category")
        XCTAssertEqual(audio.setCalls, 1)
        XCTAssertEqual(audio.category, .playback)
    }

    /// A live call (`.playAndRecord`) or the voice recorder (`.record`) owns the shared session: a cue arriving then
    /// stays silent and never switches the category to `.ambient`, which has no audio input and would drop the
    /// microphone mid-call or cut the recording off.
    func testACueDuringACallOrARecordingStaysSilentAndLeavesTheCategoryAlone() {
        for capturing in [FakeAudioSession.Category.playAndRecord, .record] {
            let audio = FakeAudioSession()
            audio.category = capturing
            var starts = 0

            audio.cueSession.play { starts += 1 }

            XCTAssertEqual(starts, 0, "a cue played while \(capturing) held the session")
            XCTAssertEqual(audio.setCalls, 0, "a cue changed the category while \(capturing) held the session")
            XCTAssertEqual(audio.category, capturing)
        }
    }

    func testAMissingCueFileTouchesNothing() {
        let audio = FakeAudioSession()
        audio.category = .playAndRecord

        audio.cueSession.play(nil)

        XCTAssertEqual(audio.setCalls, 0)
        XCTAssertEqual(audio.category, .playAndRecord)
    }
}
