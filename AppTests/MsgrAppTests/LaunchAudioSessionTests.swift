import AVFoundation
@testable import MsgrAppShell
import UIKit
import XCTest

/// MSGR-4.28-IOS: launching or foregrounding msgr must leave another app's music or video playing. The only audio the
/// launch path builds is `MessageSounds` (the in-app cues, `MessageSounds.shared` via
/// `AppEnvironment.makeMessageSounds(setting:)`), and its `AVAudioPlayer.prepareToPlay()` calls take the shared
/// `AVAudioSession` — so they must run under the mixable `.ambient` category, never the process default
/// `.soloAmbient`, which interrupts other apps' audio.
///
/// Runs in the launched app against the REAL shared session (the simulator hosts no second audio app; the cross-app
/// observation is docs/manual-tests.md's MSGR-4.28-IOS section). Red against the pre-fix `MessageSounds`, which
/// prepared both players at init under whatever category the session held: the session still read `.soloAmbient`.
/// The whole launch / background / foreground path, without any reset, is LaunchAudioSessionUITests.
@MainActor
final class LaunchAudioSessionTests: XCTestCase {
    /// Exclusive categories: each interrupts other apps' audio once the session is active.
    private static let nonMixable: [AVAudioSession.Category] = [.soloAmbient, .playback, .playAndRecord, .record]

    override func setUp() async throws {
        // A fresh launch's session: the default category, inactive. Other app-hosted suites leave a call category.
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false)
        try session.setCategory(.soloAmbient)
    }

    func testBuildingTheMessageCuesLeavesTheSessionMixable() {
        let sounds = MessageSounds(bundle: .main)

        let category = AVAudioSession.sharedInstance().category
        XCTAssertEqual(category, .ambient, "the cue players were prepared under \(category.rawValue)")
        XCTAssertFalse(Self.nonMixable.contains(category))
        withExtendedLifetime(sounds) {}
    }

    /// Foregrounding through the observer the REAL launch installed (`LaunchAudioSession`, from the delegate's
    /// didFinishLaunching) puts a session left in `.soloAmbient` back in the mixable `.ambient`. Waits on the
    /// category itself, bounded, since the observer runs on the main queue.
    func testForegroundingRestoresTheMixableCategory() async {
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .soloAmbient)

        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

        let mixable = expectation(
            for: NSPredicate { _, _ in AVAudioSession.sharedInstance().category == .ambient }, evaluatedWith: nil
        )
        await fulfillment(of: [mixable], timeout: 5)
    }

    /// A foregrounding during a capture (a call or the recorder still running) leaves its category alone.
    func testForegroundingDuringACaptureLeavesTheCategoryAlone() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat)
        defer { try? session.setCategory(.soloAmbient) }

        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

        XCTAssertEqual(session.category, .playAndRecord)
    }

    /// Built while a capture category holds the session (a call or the recorder), the cues leave it alone and defer
    /// their preload instead of switching the category or preparing a player under it.
    func testBuildingTheCuesDuringACaptureLeavesTheCategoryAlone() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat)
        defer { try? session.setCategory(.soloAmbient) }

        let sounds = MessageSounds(bundle: .main)

        XCTAssertEqual(session.category, .playAndRecord)
        withExtendedLifetime(sounds) {}
    }
}
