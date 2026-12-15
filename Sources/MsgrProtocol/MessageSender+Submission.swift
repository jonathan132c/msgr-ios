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

    /// Archives the session with `recipient`'s device `deviceId` and drops that device's stored screenshot-lock report
    /// (MSGR-11.268-IOS). Called ONLY from the relay's 409 `extraDevices` / 410 `staleDevices` handlers (1:1, group
    /// and own-device retries), so the device is unlinked or re-registered and its report goes with its session; for
    /// the own aci there is no direct conversation and the drop is a no-op. A storage failure fails the send as
    /// `.storage`, like `archiveSession`. Reset secure session archives through the store alone and keeps the reports.
    func archive(_ recipient: String, deviceId: Int) throws(MessageSendFailure) {
        guard let id = UInt32(exactly: deviceId) else { throw .deviceListRejected }
        let address = try address(recipient, id)
        try storage {
            try store.archiveSession(for: address)
            try messages.forgetScreenshotLockReport(peerAci: recipient, deviceId: id)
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
