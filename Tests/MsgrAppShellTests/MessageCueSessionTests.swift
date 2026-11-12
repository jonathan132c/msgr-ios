@testable import MsgrAppShell
import XCTest

/// The shared audio session as the cues see it: its category, changed by "other components" in the test the way
/// voice-message playback, the recorder and calls change the real one, plus whether it accepts a category change.
@MainActor
private final class FakeAudioSession {
    enum Category: Equatable {
        case soloAmbient, ambient, playAndRecord, record
    }

    var category: Category = .soloAmbient
    var refusesChanges = false
    private(set) var setCalls = 0

    var cueSession: MessageCueSession {
        MessageCueSession(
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
@MainActor
final class MessageCueSessionTests: XCTestCase {
    func testEveryCueStartsUnderAmbientEvenAfterAnotherComponentChangedTheCategory() {
        let audio = FakeAudioSession()
        let session = audio.cueSession
        var categoriesAtStart: [FakeAudioSession.Category] = []
        let cue = { categoriesAtStart.append(audio.category) }

        session.play(cue)
        audio.category = .playAndRecord // a voice message played; its stop() leaves the category
        session.play(cue)
        audio.category = .record // a voice message was recorded
        session.play(cue)
        audio.category = .playAndRecord // a call happened
        session.play(cue)

        XCTAssertEqual(categoriesAtStart, [.ambient, .ambient, .ambient, .ambient])
        XCTAssertEqual(audio.setCalls, 4)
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
        audio.category = .playAndRecord
        audio.refusesChanges = true
        var starts = 0

        audio.cueSession.play { starts += 1 }

        XCTAssertEqual(starts, 0, "a cue never plays under a non-ambient category")
        XCTAssertEqual(audio.setCalls, 1)
        XCTAssertEqual(audio.category, .playAndRecord)
    }

    func testAMissingCueFileTouchesNothing() {
        let audio = FakeAudioSession()
        audio.category = .playAndRecord

        audio.cueSession.play(nil)

        XCTAssertEqual(audio.setCalls, 0)
        XCTAssertEqual(audio.category, .playAndRecord)
    }
}
