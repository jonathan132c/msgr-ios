import MsgrCore

extension CallKitBridge {
    /// What the system shows for a content-free push until its offer is decrypted.
    nonisolated static let placeholderName = "Incoming call"

    static func systemReason(_ reason: CallEndReason) -> CallSystemEndReason {
        switch reason {
        case .hangup, .busy: .remoteEnded
        case .failed: .failed
        case .timeout: .unanswered
        }
    }
}
