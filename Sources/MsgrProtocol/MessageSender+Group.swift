import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Group sending with sender keys (MSGR-6.3-IOS).
///
/// Invariants:
/// - Before this device's first message to a group — and again after every rotation, which clears
///   `sender_key_distributed` and every sender key of the group — a LibSignalClient `SenderKeyDistributionMessage` for
///   (this device, distribution id = the group id) goes 1:1 to every member as a `senderKeyDistribution` document,
///   through `submit` (sessions, 409 / 410 retry and all). Only then is the flag set.
/// - The content is `groupEncrypt`ed ONCE and `PUT /groups/{id}/messages` carries those same bytes for every member
///   device, envelope type `ciphertext`, `destinationRegistrationId` from the device's session.
/// - A 409 / 410 earns exactly ONE retry: extra and stale sessions are archived, missing and stale devices get a
///   session from `GET /keys/{aci}/{id}` and the distribution message again (1:1), then the batch is rebuilt.
/// - The group key itself reaches a member only inside a 1:1 `groupKey` document (`sendGroupKey`). Nothing here logs.
public extension MessageSender {
    /// Stores `body` as a pending outgoing text in the group conversation `conversationID`, sends it to every member
    /// and marks it `sent`. Returns the message id; on a failure the row stays pending.
    @discardableResult
    func sendGroupText(
        conversationID: String,
        body: String,
        groups: GroupStore
    ) async throws(MessageSendFailure) -> String {
        guard let record = try storage({ try groups.group(conversationID: conversationID) }) else {
            throw .conversationNotFound
        }
        let timer = try storage { try messages.timerSeconds(conversationID: conversationID) }
        let timestamp = nextTimestamp()
        let id = try storage {
            try messages.insertOutgoing(conversationID: conversationID, body: body, quote: nil, timestamp: timestamp)
        }
        let document = ContentDocument.text(timestamp: timestamp, body: body, quote: nil, expireTimerSeconds: timer)
        try await submitGroup(document, timestamp: timestamp, record: record, groups: groups)
        try storage { try messages.markSent(messageID: id) }
        return id
    }

    /// Sends `groupID`'s `key` at `revision` 1:1 to every device of each of `acis` (a `groupKey` document).
    func sendGroupKey(groupID: String, key: Data, revision: Int, to acis: [String]) async throws(MessageSendFailure) {
        let document = ContentDocument.groupKey(groupId: groupID, key: key, revision: revision)
        for aci in acis {
            try await submit(document, timestamp: nextTimestamp(), to: aci)
        }
    }
}

extension MessageSender {
    /// Distributes this device's sender key when the group needs it, then group-encrypts `document` once and submits
    /// it to every member device with the single 409 / 410 retry.
    func submitGroup(
        _ document: ContentDocument,
        timestamp: Int64,
        record: GroupRecord,
        groups: GroupStore
    ) async throws(MessageSendFailure) {
        let local = try localAddress()
        guard let distributionId = UUID(uuidString: record.id) else { throw .conversationNotFound }
        let recipients = record.recipients(excluding: local.name)
        guard !recipients.isEmpty else { return }
        if !record.senderKeyDistributed {
            let distribution = try distributionDocument(
                groupID: record.id,
                distributionId: distributionId,
                local: local
            )
            for aci in recipients {
                try await submit(distribution, timestamp: nextTimestamp(), to: aci)
            }
            try storage { try groups.setSenderKeyDistributed(groupID: record.id, true) }
        }
        try await ensureSessions(recipients, groupID: record.id, distributionId: distributionId, local: local)
        let content: Data
        do {
            content = try groupEncrypt(
                ContentPadding.pad(document.encoded()),
                from: local,
                distributionId: distributionId,
                store: store,
                context: context
            ).serialize()
        } catch {
            throw .encryptionFailed
        }
        var retried = false
        while true {
            let batch = try groupBatch(content, to: recipients, timestamp: timestamp)
            guard !batch.messages.isEmpty else { throw .noDevices }
            guard let error = await groupRejection(of: batch, groupID: record.id) else { return }
            guard !retried else { throw Self.finalGroupFailure(error) }
            retried = true
            try await correctGroupDevices(
                after: error,
                groupID: record.id,
                distributionId: distributionId,
                local: local
            )
        }
    }

    /// This device's `senderKeyDistribution` document for the group (LibSignalClient creates the sender-key record on
    /// first use).
    private func distributionDocument(
        groupID: String,
        distributionId: UUID,
        local: ProtocolAddress
    ) throws(MessageSendFailure) -> ContentDocument {
        do {
            let message = try SenderKeyDistributionMessage(
                from: local,
                distributionId: distributionId,
                store: store,
                context: context
            )
            return .senderKeyDistribution(groupId: groupID, distributionMessage: Data(message.serialize()))
        } catch {
            throw .encryptionFailed
        }
    }

    /// Gives every recipient without a usable session one (`GET /keys/{aci}/*`) and, since a fresh session means that
    /// device may never have received it, this device's distribution message.
    private func ensureSessions(
        _ recipients: [String],
        groupID: String,
        distributionId: UUID,
        local: ProtocolAddress
    ) async throws(MessageSendFailure) {
        var missing: [String] = []
        for aci in recipients where try activeDevices(aci).isEmpty {
            missing.append(aci)
        }
        guard !missing.isEmpty else { return }
        let distribution = try distributionDocument(groupID: groupID, distributionId: distributionId, local: local)
        for aci in missing {
            try await submit(distribution, timestamp: nextTimestamp(), to: aci)
        }
    }

    /// One entry per member device holding a session: the same `content` everywhere, type `ciphertext`.
    private func groupBatch(
        _ content: Data,
        to recipients: [String],
        timestamp: Int64
    ) throws(MessageSendFailure) -> GroupMessageBatch {
        var entries: [GroupMessageBatch.Message] = []
        for aci in recipients {
            for deviceId in try activeDevices(aci) {
                let address = try address(aci, deviceId)
                let registrationId: UInt32
                do {
                    guard let session = try store.loadSession(for: address, context: context) else { continue }
                    registrationId = try session.remoteRegistrationId()
                } catch {
                    throw .encryptionFailed
                }
                entries.append(
                    GroupMessageBatch.Message(
                        destinationAci: aci,
                        destinationDeviceId: Int(deviceId),
                        destinationRegistrationId: Int(registrationId),
                        type: "ciphertext",
                        content: content
                    )
                )
            }
        }
        return GroupMessageBatch(timestamp: timestamp, messages: entries)
    }

    /// Submits `batch`; nil when the server accepted it, else why it did not.
    private func groupRejection(of batch: GroupMessageBatch, groupID: String) async -> MsgrAPIError? {
        do throws(MsgrAPIError) {
            try await client.submitGroupMessages(groupID: groupID, batch: batch)
            return nil
        } catch {
            return error
        }
    }

    /// Applies a group 409 / 410 before the one retry: extra and stale sessions archived, missing and stale devices
    /// given a session and this device's distribution message.
    private func correctGroupDevices(
        after error: MsgrAPIError,
        groupID: String,
        distributionId: UUID,
        local: ProtocolAddress
    ) async throws(MessageSendFailure) {
        var needDistribution: [String] = []
        if let mismatch = GroupMismatchedDevices(error) {
            for device in mismatch.extraDevices {
                try archive(device.aci.lowercased(), deviceId: device.deviceId)
            }
            for device in mismatch.missingDevices {
                try await establishSessions(device.aci.lowercased(), deviceId: device.deviceId, local: local)
                needDistribution.append(device.aci.lowercased())
            }
        } else if let stale = GroupStaleDevices(error) {
            for device in stale.staleDevices {
                try archive(device.aci.lowercased(), deviceId: device.deviceId)
                try await establishSessions(device.aci.lowercased(), deviceId: device.deviceId, local: local)
                needDistribution.append(device.aci.lowercased())
            }
        } else {
            throw Self.finalGroupFailure(error)
        }
        guard !needDistribution.isEmpty else { return }
        let distribution = try distributionDocument(groupID: groupID, distributionId: distributionId, local: local)
        var seen = Set<String>()
        for aci in needDistribution where seen.insert(aci).inserted {
            try await submit(distribution, timestamp: nextTimestamp(), to: aci)
        }
    }

    /// What a group submission error means once no retry is left.
    private static func finalGroupFailure(_ error: MsgrAPIError) -> MessageSendFailure {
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
