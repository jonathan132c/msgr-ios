import Foundation
import MsgrProtocol

/// The media stack's audio switch, recorded in order (moved out of CallKitTestDoubles.swift for MSGR-8.12-IOS).
final class RecordingCallAudio: CallAudioSessionControlling, @unchecked Sendable {
    enum Step: Equatable {
        case systemOwned
        /// The session configured before the system activates it: for an answer (MSGR-8.12-IOS, `prepareForAnswer`)
        /// or an outgoing start (MSGR-8.11-IOS, `prepareCallAudio`).
        case prepared(video: Bool)
        case activated
        case deactivated
        case stopped

        /// `useSystemActivation`, `prepareForAnswer` and `prepareCallAudio` configure the session; they never switch
        /// audio.
        var isConfiguration: Bool {
            switch self {
            case .systemOwned, .prepared: true
            case .activated, .deactivated, .stopped: false
            }
        }
    }

    private let lock = NSLock()
    private var recorded: [Step] = []

    var steps: [Step] {
        lock.withLock { recorded }
    }

    /// The steps that switch audio (configuration excluded).
    var audioSteps: [Step] {
        steps.filter { !$0.isConfiguration }
    }

    func useSystemActivation() {
        lock.withLock { recorded.append(.systemOwned) }
    }

    func prepareForAnswer(video: Bool) {
        lock.withLock { recorded.append(.prepared(video: video)) }
    }

    func prepareCallAudio(video: Bool) {
        lock.withLock { recorded.append(.prepared(video: video)) }
    }

    func systemActivated() {
        lock.withLock { recorded.append(.activated) }
    }

    func systemDeactivated() {
        lock.withLock { recorded.append(.deactivated) }
    }

    func stopCallAudio() {
        lock.withLock { recorded.append(.stopped) }
    }
}
