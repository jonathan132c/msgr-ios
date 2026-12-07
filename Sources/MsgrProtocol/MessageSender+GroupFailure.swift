import MsgrAPI

extension MessageSender {
    /// What a group submission error means once no retry is left (`submitGroup`'s single 409 / 410 retry spent).
    static func finalGroupFailure(_ error: MsgrAPIError) -> MessageSendFailure {
        if GroupMismatchedDevices(error) != nil || GroupStaleDevices(error) != nil {
            return .deviceListRejected
        }
        switch error {
        case .missingCredential: return .missingCredential
        case .http(status: 404, body: _), .http(status: 403, body: _): return .conversationNotFound
        default: return .network
        }
    }
}
