import Foundation
import MsgrProtocol

/// The media stack's audio switch, recorded in order (moved out of CallKitTestDoubles.swift for MSGR-8.12-IOS).
final class RecordingCallAudio: CallAudioSessionControlling, @unchecked Sendable {
    enum Step: Equatable {
        case systemOwned
        /// MSGR-8.12-IOS: the session configured for an answer before the system activates it.
        case prepared(video: Bool)
        case activated
        case deactivated
        case stopped
    }

    private let lock = NSLock()
    private var recorded: [Step] = []

    var steps: [Step] {
        lock.withLock { recorded }
    }

    /// The steps that switch audio (`useSystemActivation` and `prepareForAnswer` are configuration, not audio).
    var audioSteps: [Step] {
        steps.filter {
            if case .prepared = $0 {
                return false
            }
            return $0 != .systemOwned
        }
    }

    func useSystemActivation() {
        lock.withLock { recorded.append(.systemOwned) }
    }

    func prepareForAnswer(video: Bool) {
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
