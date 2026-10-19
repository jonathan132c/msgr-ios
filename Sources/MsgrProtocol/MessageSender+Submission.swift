import Foundation
import LibSignalClient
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

    /// Applies a 409 / 410 to the local sessions before the one retry: extra and stale sessions are archived, missing
    /// and stale devices get a fresh session from `GET /keys/{aci}/{id}`. Any other error ends the send. (Moved here
    /// from MessageSender.swift by MSGR-8.3-IOS for that file's length limit.)
    func correctDeviceList(
        after error: MsgrAPIError,
        recipient: String,
        local: ProtocolAddress
    ) async throws(MessageSendFailure) {
        switch error {
        case let .mismatchedDevices(mismatch):
            for deviceId in mismatch.extraDevices {
                try archive(recipient, deviceId: deviceId)
            }
            for deviceId in mismatch.missingDevices {
                try await establishSessions(recipient, deviceId: deviceId, local: local)
            }
        case let .staleDevices(stale):
            for deviceId in stale.staleDevices {
                try archive(recipient, deviceId: deviceId)
                try await establishSessions(recipient, deviceId: deviceId, local: local)
            }
        default:
            throw Self.finalFailure(error)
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
