@testable import MsgrAppShell
import XCTest

/// The shared audio session as the cue preload sees it, recording every step in order so a test can tell whether a
/// player was prepared before or after the category became `.ambient`.
@MainActor
private final class RecordingAudioSession {
    enum Category: Equatable {
        case soloAmbient, ambient, playAndRecord, record
    }

    var category: Category = .soloAmbient
    /// Each preload, with the category the session held while that player was prepared.
    private(set) var loads: [(cue: MessageCuePlayers<String>.Cue, category: Category)] = []
    private(set) var setCalls = 0
    var missingCues: Set<MessageCuePlayers<String>.Cue> = []

    var cueSession: MessageCueSession {
        MessageCueSession(
            isCapturing: { [self] in category == .playAndRecord || category == .record },
            isAmbient: { [self] in category == .ambient },
            setAmbient: { [self] in
                setCalls += 1
                category = .ambient
                return true
            }
        )
    }

    func players() -> MessageCuePlayers<String> {
        MessageCuePlayers(session: cueSession) { [self] cue in
            loads.append((cue, category))
            return missingCues.contains(cue) ? nil : "\(cue)"
        }
    }
}

/// MSGR-4.28-IOS AC3 (the `swift test` leg; the app-hosted LaunchAudioSessionTests runs the real session): the cue
/// players are prepared only after `.ambient` was confirmed, never under the launch default `.soloAmbient` or a capture
/// category. Red against the pre-fix `MessageSounds`, which prepared both players at init under whatever category the
/// session held — that type is iOS-only and had no seam, so its pre-fix red is LaunchAudioSessionTests'.
@MainActor
final class MessageCuePlayersTests: XCTestCase {
    func testBuildingAtLaunchConfirmsAmbientBeforePreparingEitherPlayer() {
        let audio = RecordingAudioSession()

        let players = audio.players()

        XCTAssertEqual(audio.loads.map(\.cue), [.incoming, .outgoing])
        XCTAssertEqual(audio.loads.map(\.category), [.ambient, .ambient], "a player was prepared before .ambient")
        XCTAssertEqual(audio.setCalls, 1)
        XCTAssertEqual(players.player(for: .incoming), "incoming")
        XCTAssertEqual(players.player(for: .outgoing), "outgoing")
        XCTAssertEqual(audio.loads.count, 2, "players are prepared once")
    }

    /// Built while a call or the recorder holds the session: nothing is prepared and the category is left alone; the
    /// first cue after the capture ended prepares both, under `.ambient`.
    func testBuildingDuringACaptureDefersThePreloadToTheFirstAmbientPlay() {
        for capturing in [RecordingAudioSession.Category.playAndRecord, .record] {
            let audio = RecordingAudioSession()
            audio.category = capturing

            let players = audio.players()
            XCTAssertNil(players.player(for: .incoming), "a cue during \(capturing) got a player")

            XCTAssertTrue(audio.loads.isEmpty, "a player was prepared while \(capturing) held the session")
            XCTAssertEqual(audio.setCalls, 0)
            XCTAssertEqual(audio.category, capturing)

            audio.category = .soloAmbient // the capture ended
            XCTAssertEqual(players.player(for: .outgoing), "outgoing")
            XCTAssertEqual(audio.loads.map(\.category), [.ambient, .ambient])
        }
    }

    func testAMissingFileLeavesOnlyThatCueSilentAndIsNotRetried() {
        let audio = RecordingAudioSession()
        audio.missingCues = [.incoming]

        let players = audio.players()

        XCTAssertNil(players.player(for: .incoming))
        XCTAssertEqual(players.player(for: .outgoing), "outgoing")
        XCTAssertEqual(audio.loads.count, 2)
    }
}
