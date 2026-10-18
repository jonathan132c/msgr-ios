import Foundation
import MsgrAPI

/// The one `PUT /messages/{aci}` round and how its refusal reads, shared by the peer path (`MessageSender.submit`) and
/// the own-device fan-out (`MessageSender+Sync`, MSGR-7.3-IOS). Kept apart so `MessageSender.swift` stays within the
/// file length limit. Nothing here logs.
extension MessageSender {
    /// Submits `batch`; nil when the server accepted it, else why it did not.
    func rejection(of batch: OutgoingMessageBatch, to recipient: String) async -> MsgrAPIError? {
        do throws(MsgrAPIError) {
            try await client.sendMessages(to: recipient, batch: batch)
            return nil
        } catch {
            return error
        }
    }

    /// What a submission error means once no retry is left.
    static func finalFailure(_ error: MsgrAPIError) -> MessageSendFailure {
        switch error {
        case .mismatchedDevices, .staleDevices: .deviceListRejected
        case .missingCredential: .missingCredential
        case let .rateLimited(retryAfter): .rateLimited(retryAfter: retryAfter)
        default: .network
        }
    }
}
