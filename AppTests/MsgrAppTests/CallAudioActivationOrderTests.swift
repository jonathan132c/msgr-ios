import AVFoundation
import Foundation
@testable import MsgrCalls
import WebRTC
import XCTest

/// MSGR-8.12-IOS: on the answer path CallKit's `didActivate` can reach the media stack BEFORE the call's peer
/// connection configured the session (the answer is fulfilled at once; TURN, the pull and the connection come after),
/// while an outgoing call configures first. Whatever the order, WebRTC must see the activation AFTER the session is
/// configured for the call, exactly once per CallKit activation, and never a stale one after the call's audio went
/// off. Pinned per `CallAudioActivation` instance over a recording session; device audibility is
/// docs/manual-tests.md's MSGR-8.12-IOS section.
final class CallAudioActivationOrderTests: XCTestCase {
    /// Foreground Accept: answer fulfilled, `didActivate`, then the accept builds the peer connection.
    func testAnAnswerActivatedBeforeConfigurationIsRedeliveredAfterIt() throws {
        let session = RecordingAudioSession()
        let audio = CallAudioActivation(session: session)
        XCTAssertTrue(audio.useSystemActivation())
        audio.systemActivated()
        try audio.configure(video: false)
        XCTAssertEqual(session.steps, [.manualAudio, .activation, .configure(video: false), .redelivery])
        XCTAssertTrue(session.audioEnabled)
    }

    /// Lock-screen answer of a PushKit placeholder: activation lands before the offer was even pulled; the call's
    /// configuration (and any later one in the same activation) re-delivers it once.
    func testAPlaceholderAnsweredBeforeItsOfferIsRedeliveredOnce() throws {
        let session = RecordingAudioSession()
        let audio = CallAudioActivation(session: session)
        XCTAssertTrue(audio.useSystemActivation())
        XCTAssertFalse(audio.useSystemActivation())
        audio.systemActivated()
        try audio.configure(video: true)
        try audio.configure(video: true)
        XCTAssertEqual(session.steps, [
            .manualAudio, .activation, .configure(video: true), .redelivery, .configure(video: true),
        ])
        XCTAssertTrue(session.audioEnabled)
    }

    /// The outgoing order (and an answer whose session was prepared before it was fulfilled) is unchanged: one
    /// activation, after configuration, nothing re-delivered — the caller-still-hears regression pin.
    func testTheOutgoingOrderIsUnchanged() throws {
        let session = RecordingAudioSession()
        let audio = CallAudioActivation(session: session)
        XCTAssertTrue(audio.useSystemActivation())
        try audio.configure(video: false)
        audio.systemActivated()
        try audio.configure(video: false)
        XCTAssertEqual(session.steps, [
            .manualAudio, .configure(video: false), .activation, .configure(video: false),
        ])
        XCTAssertTrue(session.audioEnabled)
    }

    /// A configuration after `didDeactivate` or after the call's own stop never turns audio back on: the two
    /// distinct off paths both clear the activation.
    func testNoActivationIsRedeliveredAfterDeactivationOrStop() throws {
        for systemEnd in [true, false] {
            let session = RecordingAudioSession()
            let audio = CallAudioActivation(session: session)
            XCTAssertTrue(audio.useSystemActivation())
            audio.systemActivated()
            if systemEnd {
                audio.systemDeactivated()
            } else {
                audio.stopCallAudio()
            }
            try audio.configure(video: false)
            XCTAssertFalse(session.steps.contains(.redelivery), "a stale activation was re-delivered")
            XCTAssertFalse(session.audioEnabled)
        }
    }

    /// Two answered calls back to back: each CallKit activation is re-delivered once, to its own call.
    func testSequentialCallsRedeliverOncePerActivation() throws {
        let session = RecordingAudioSession()
        let audio = CallAudioActivation(session: session)
        XCTAssertTrue(audio.useSystemActivation())
        for _ in 0 ..< 2 {
            audio.systemActivated()
            try audio.configure(video: false)
            audio.stopCallAudio()
            audio.systemDeactivated()
        }
        XCTAssertEqual(session.steps, [
            .manualAudio,
            .activation, .configure(video: false), .redelivery, .disabled, .deactivation,
            .activation, .configure(video: false), .redelivery, .disabled, .deactivation,
        ])
        XCTAssertFalse(session.audioEnabled)
    }

    /// A refused configuration re-delivers nothing; the call's next successful one still does.
    func testAFailedConfigurationKeepsTheActivationPending() throws {
        let session = RecordingAudioSession()
        let audio = CallAudioActivation(session: session)
        XCTAssertTrue(audio.useSystemActivation())
        audio.systemActivated()
        session.refuses = true
        XCTAssertThrowsError(try audio.configure(video: false))
        session.refuses = false
        try audio.configure(video: false)
        XCTAssertEqual(session.steps, [.manualAudio, .activation, .configure(video: false), .redelivery])
    }

    /// The app activates the session itself only until CallKit owns it.
    func testTheAppNeverActivatesASystemOwnedSession() {
        let session = RecordingAudioSession()
        let audio = CallAudioActivation(session: session)
        audio.activate()
        audio.deactivate()
        XCTAssertTrue(audio.useSystemActivation())
        audio.activate()
        audio.deactivate()
        XCTAssertEqual(session.steps, [.active(true), .active(false), .manualAudio])
    }

    /// The production session over the same answer order: play-and-record in voice-chat mode, WebRTC told it is
    /// active, call audio on. (The process-wide session is restored afterwards.)
    func testTheProductionSessionEndsConfiguredActiveAndEnabledOnTheAnswerOrder() throws {
        let rtc = RTCAudioSession.sharedInstance()
        let manual = rtc.useManualAudio
        let enabled = rtc.isAudioEnabled
        defer {
            rtc.useManualAudio = manual
            rtc.isAudioEnabled = enabled
        }
        let driver = RTCCallAudioSession()
        let audio = CallAudioActivation(session: driver)
        XCTAssertTrue(audio.useSystemActivation())
        audio.systemActivated()
        try audio.configure(video: false)
        let native = AVAudioSession.sharedInstance()
        XCTAssertEqual(native.category, .playAndRecord)
        XCTAssertEqual(native.mode, .voiceChat)
        XCTAssertTrue(rtc.isActive)
        XCTAssertTrue(rtc.isAudioEnabled)
        audio.stopCallAudio()
        audio.systemDeactivated()
        XCTAssertFalse(rtc.isActive)
        XCTAssertFalse(rtc.isAudioEnabled)
    }
}

/// Records the session calls in order; `audioEnabled` follows them the way `RTCAudioSession.isAudioEnabled` would.
private final class RecordingAudioSession: CallAudioSessionDriving, @unchecked Sendable {
    enum Step: Equatable {
        case manualAudio
        case configure(video: Bool)
        case activation
        case redelivery
        case deactivation
        case disabled
        case active(Bool)
    }

    enum Failure: Error { case refused }

    private let lock = NSLock()
    private var recorded: [Step] = []
    private var enabled = false
    private var refusing = false

    var steps: [Step] {
        lock.withLock { recorded }
    }

    var audioEnabled: Bool {
        lock.withLock { enabled }
    }

    var refuses: Bool {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }

    private func record(_ step: Step, enabled value: Bool? = nil) {
        lock.withLock {
            recorded.append(step)
            if let value {
                enabled = value
            }
        }
    }

    func configure(video: Bool) throws {
        if refuses {
            throw Failure.refused
        }
        record(.configure(video: video))
    }

    func useManualAudio() {
        record(.manualAudio, enabled: false)
    }

    func deliverActivation() {
        record(.activation, enabled: true)
    }

    func redeliverActivation() {
        record(.redelivery, enabled: true)
    }

    func deliverDeactivation() {
        record(.deactivation, enabled: false)
    }

    func disableAudio() {
        record(.disabled, enabled: false)
    }

    func setActive(_ active: Bool) {
        record(.active(active))
    }
}
