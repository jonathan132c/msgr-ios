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
///   device, envelope type `ciphertext`, `destinationRegistrationId` from the device's session. "Every member device"
///   is the relay's rule: every active member device except this sending one — this account's OTHER devices (a
///   linked desktop) included, or the relay answers 409 on every send. They get the batch item only: no group key and
///   no distribution message goes 1:1 to the own aci (linked clients refuse a group envelope from their own aci).
/// - A 409 / 410 earns exactly ONE retry: extra and stale sessions are archived, missing and stale devices get a
///   session from `GET /keys/{aci}/{id}` and (other members' devices only) the distribution message again (1:1),
///   then the batch is rebuilt.
/// - The group key itself reaches a member only inside a 1:1 `groupKey` document (`sendGroupKey`). Every member owed
///   it is recorded in `group_key_pending` BEFORE the fan-out and cleared once their send was accepted; a member a
///   fan-out missed is re-sent the current key ahead of this device's next group send.
/// - Every per-member 1:1 fan-out (key, sender-key distribution, session repair) runs at most `fanOutWidth` sends
///   concurrently and attempts EVERY member even when one fails; the first failure (in member order) is thrown after
///   the whole fan-out finished. Nothing here logs.
/// - The roster a send reads is the stored one; `GroupManager.sendText` (the shell's path) refreshes it from the server
///   first, and without a confirmed roster no new sender key is distributed (`rosterConfirmed`).
public extension MessageSender {
    /// Stores `body` as a pending outgoing text in the group conversation `conversationID`, sends it to every member
    /// and marks it `sent`. Returns the message id; on a failure the row stays pending.
    ///
    /// `rosterConfirmed` is false when the caller could not take the roster from the server first
    /// (`GroupManager.sendText`): then a group whose sender key still has to be distributed (first send, or after a
    /// rotation) fails with `.network` before anything leaves, so the new chain never reaches a member only the stale
    /// roster still lists.
    @discardableResult
    func sendGroupText(
        conversationID: String,
        body: String,
        groups: GroupStore,
        rosterConfirmed: Bool = true,
        messageID: String? = nil
    ) async throws(MessageSendFailure) -> String {
        guard let record = try storage({ try groups.group(conversationID: conversationID) }) else {
            throw .conversationNotFound
        }
        let timer = try storage { try messages.timerSeconds(conversationID: conversationID) }
        let timestamp = nextTimestamp()
        let id = try storage {
            try messages.insertOutgoingText(
                conversationID: conversationID, body: body, quote: nil, timestamp: timestamp, messageID: messageID
            ).id
        }
        let document = ContentDocument.text(timestamp: timestamp, body: body, quote: nil, expireTimerSeconds: timer)
        guard rosterConfirmed || record.senderKeyDistributed else { throw .network }
        try await submitGroup(document, timestamp: timestamp, record: record, groups: groups, keys: .distribute)
        try storage { try messages.markSent(messageID: id) }
        // MSGR-6.19-IOS: the own other devices' copy, best effort (MessageSender+GroupSync.swift).
        await syncGroupSent(document, groupID: record.id, timestamp: timestamp)
        return id
    }

    /// MSGR-22.2-IOS: a typing indicator for the group conversation `conversationID`, through the SAME group send path
    /// as its texts (`submitGroup`: sender-key encrypted once, `PUT /groups/{id}/messages`, one 409 / 410 retry),
    /// carrying the group's id as `groupId` (the vectors' bytes, ContentDocument+GroupTyping.swift). False, with
    /// nothing sent, while Typing indicators is off (the 1:1 `sendTyping`'s gate). No row is stored and nothing is
    /// marked sent: typing is an ephemeral signal.
    ///
    /// - The roster is the stored one: unlike `GroupManager.sendText`, no `GET /groups/{id}` precedes a signal sent at
    ///   most every 10 s, and a stale roster costs nothing here (a receiver applies a group typing only from an active
    ///   member of a group it holds). Because that roster is unconfirmed, a group whose sender key still has to be
    ///   distributed (before this device's first text, or after a rotation: `senderKeyDistributed` is false) fails
    ///   with `.network` before anything leaves; the caller drops the signal.
    /// - MSGR-11.167-IOS: a typing hands out no key material of its own (`GroupKeyDelivery.skip`): no owed group key is
    ///   redelivered (members still owed it stay owed until the next text) and a member without a session gets no
    ///   session or distribution message — that member simply misses this ephemeral signal. The one exception is the
    ///   batch's single 409 / 410 retry, which, exactly as for a text, gives the devices the relay named a session and
    ///   this device's distribution message, since the relay has just confirmed them as members' devices.
    /// - The batch items are envelope type `ciphertext`, like every group batch: msgr-android's `GroupSender` admits
    ///   only that, so a `typing` tag here would make the signal undeliverable to its members (iOS's `decryptGroup`
    ///   also admits msgr-desktop's `typing` items since MSGR-6.18-IOS).
    @discardableResult
    func sendGroupTyping(
        _ action: TypingAction,
        conversationID: String,
        groups: GroupStore
    ) async throws(MessageSendFailure) -> Bool {
        guard preferences().typingIndicators else { return false }
        guard let record = try storage({ try groups.group(conversationID: conversationID) }) else {
            throw .conversationNotFound
        }
        guard record.senderKeyDistributed else { throw .network }
        let timestamp = nextTimestamp()
        let document = ContentDocument.typing(action, timestamp: timestamp, groupId: record.id)
        try await submitGroup(document, timestamp: timestamp, record: record, groups: groups, keys: .skip)
        return true
    }

    /// Sends `groupID`'s `key` at `revision` 1:1 to every device of each of `acis` (a `groupKey` document),
    /// concurrently and bounded. The members are recorded as owed the key first and cleared as their sends succeed, so
    /// whoever a failure (or a crash) left out is re-sent the key before the next group send; throws the first
    /// failure once every member was attempted.
    func sendGroupKey(
        groupID: String,
        key: Data,
        revision: Int,
        to acis: [String],
        groups: GroupStore
    ) async throws(MessageSendFailure) {
        let targets = Self.unique(acis)
        guard !targets.isEmpty else { return }
        try storage { try groups.addPendingKeyRecipients(groupID: groupID, targets) }
        let document = ContentDocument.groupKey(groupId: groupID, key: key, revision: revision)
        let failures = await fanOut(document, to: targets)
        try storage {
            try groups.removePendingKeyRecipients(groupID: groupID, targets.filter { failures[$0] == nil })
        }
        if let first = targets.lazy.compactMap({ failures[$0] }).first {
            throw first
        }
    }
}

/// MSGR-11.167-IOS: whether a group submission may hand out key material ahead of its batch. Every `submitGroup`
/// caller names it (no default): a text `distribute`s, a typing signal `skip`s.
enum GroupKeyDelivery {
    /// Redeliver an owed group key, distribute the sender key when the group needs it, and give every member without
    /// a session one plus this device's distribution message.
    case distribute
    /// None of that: the content goes only to the member devices that already hold a session.
    case skip
}

extension MessageSender {
    /// Hands out key material first when `keys` is `.distribute` (an owed group key, this device's sender key when the
    /// group needs it, sessions for members without one), then group-encrypts `document` once and submits it to every
    /// member device with the single 409 / 410 retry. Every batch item carries `envelopeType`: `ciphertext` for every
    /// group text and typing (their wire bytes unchanged), `story` for a group story (MSGR-23.15-IOS).
    func submitGroup(
        _ document: ContentDocument,
        timestamp: Int64,
        record: GroupRecord,
        groups: GroupStore,
        keys: GroupKeyDelivery,
        envelopeType: String = MessageSender.groupEnvelopeType
    ) async throws(MessageSendFailure) {
        let local = try localAddress()
        guard let distributionId = UUID(uuidString: record.id) else { throw .conversationNotFound }
        let recipients = record.recipients(excluding: local.name)
        guard !recipients.isEmpty else { return }
        if case .distribute = keys {
            try await distributeKeys(
                record,
                to: recipients,
                groups: groups,
                distributionId: distributionId,
                local: local
            )
        }
        let content: Data
        do {
            content = try store.withTransaction { context in
                try groupEncrypt(
                    ContentPadding.pad(document.encoded()),
                    from: local,
                    distributionId: distributionId,
                    store: store,
                    context: context
                ).serialize()
            }
        } catch {
            throw .encryptionFailed
        }
        var retried = false
        while true {
            let batch = try groupBatch(
                content, to: recipients + [local.name], skipping: local, timestamp: timestamp, type: envelopeType
            )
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

    /// The key material a `.distribute` submission hands out before its batch: the owed group key, this device's
    /// sender key when the group needs it, and sessions (plus the distribution message) for members without one.
    private func distributeKeys(
        _ record: GroupRecord,
        to recipients: [String],
        groups: GroupStore,
        distributionId: UUID,
        local: ProtocolAddress
    ) async throws(MessageSendFailure) {
        try await redeliverGroupKey(record, to: recipients, groups: groups)
        if !record.senderKeyDistributed {
            let distribution = try distributionDocument(
                groupID: record.id,
                distributionId: distributionId,
                local: local
            )
            try await fanOutOrThrow(distribution, to: recipients)
            try storage { try groups.setSenderKeyDistributed(groupID: record.id, true) }
        }
        try await ensureSessions(recipients, groupID: record.id, distributionId: distributionId, local: local)
    }

    /// This device's `senderKeyDistribution` document for the group (LibSignalClient creates the sender-key record on
    /// first use).
    private func distributionDocument(
        groupID: String,
        distributionId: UUID,
        local: ProtocolAddress
    ) throws(MessageSendFailure) -> ContentDocument {
        do {
            return try store.withTransaction { context in
                let message = try SenderKeyDistributionMessage(
                    from: local,
                    distributionId: distributionId,
                    store: store,
                    context: context
                )
                return .senderKeyDistribution(groupId: groupID, distributionMessage: Data(message.serialize()))
            }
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
        try await fanOutOrThrow(distribution, to: missing)
    }

    /// One entry per device of `recipients` holding a session, never `local` itself: the same `content` everywhere,
    /// each item of type `type`.
    private func groupBatch(
        _ content: Data,
        to recipients: [String],
        skipping local: ProtocolAddress,
        timestamp: Int64,
        type: String
    ) throws(MessageSendFailure) -> GroupMessageBatch {
        var entries: [GroupMessageBatch.Message] = []
        for aci in recipients {
            for deviceId in try activeDevices(aci) where aci != local.name || deviceId != local.deviceId {
                let address = try address(aci, deviceId)
                let registrationId: UInt32
                do {
                    guard let session = try store.loadSession(for: address, context: NullContext()) else { continue }
                    registrationId = try session.remoteRegistrationId()
                } catch {
                    throw .encryptionFailed
                }
                entries.append(
                    GroupMessageBatch.Message(
                        destinationAci: aci,
                        destinationDeviceId: Int(deviceId),
                        destinationRegistrationId: Int(registrationId),
                        type: type,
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
    /// given a session, and those of other members this device's distribution message (never the own aci's).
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
        needDistribution.removeAll { $0 == local.name }
        guard !needDistribution.isEmpty else { return }
        let distribution = try distributionDocument(groupID: groupID, distributionId: distributionId, local: local)
        try await fanOutOrThrow(distribution, to: needDistribution)
    }

    /// Re-sends the current key to the members an earlier key fan-out missed (best effort: whoever still fails stays
    /// owed it and does not block this send — they cannot read it, as before); members no longer on the roster are
    /// simply forgotten.
    private func redeliverGroupKey(
        _ record: GroupRecord,
        to recipients: [String],
        groups: GroupStore
    ) async throws(MessageSendFailure) {
        let owed = try storage { try groups.pendingKeyRecipients(groupID: record.id) }
        guard !owed.isEmpty else { return }
        let current = Set(recipients)
        let gone = owed.filter { !current.contains($0) }
        if !gone.isEmpty {
            try storage { try groups.removePendingKeyRecipients(groupID: record.id, gone) }
        }
        let retry = owed.filter(current.contains)
        guard let key = record.key, !retry.isEmpty else { return }
        try? await sendGroupKey(groupID: record.id, key: key, revision: record.revision, to: retry, groups: groups)
    }

    /// At most this many 1:1 sends of one fan-out are in flight at once.
    static let fanOutWidth = 8

    /// `submit`s `document` to every aci in `acis` (deduplicated), at most `fanOutWidth` at a time, each with its own
    /// timestamp. Every aci is attempted even when another fails; returns the failures by aci (empty = all accepted).
    func fanOut(_ document: ContentDocument, to acis: [String]) async -> [String: MessageSendFailure] {
        var failures: [String: MessageSendFailure] = [:]
        var queue = Self.unique(acis).makeIterator()
        await withTaskGroup(of: (String, MessageSendFailure?).self) { group in
            for _ in 0 ..< Self.fanOutWidth {
                guard let aci = queue.next() else { break }
                group.addTask { await (aci, self.attempt(document, to: aci)) }
            }
            while let (aci, failure) = await group.next() {
                if let failure {
                    failures[aci] = failure
                }
                if let next = queue.next() {
                    group.addTask { await (next, self.attempt(document, to: next)) }
                }
            }
        }
        return failures
    }

    /// `fanOut`, throwing the first failure (in `acis` order) once every aci was attempted.
    private func fanOutOrThrow(_ document: ContentDocument, to acis: [String]) async throws(MessageSendFailure) {
        let failures = await fanOut(document, to: acis)
        if let first = Self.unique(acis).lazy.compactMap({ failures[$0] }).first {
            throw first
        }
    }

    /// One member's send of a fan-out; nil when it was accepted.
    private func attempt(_ document: ContentDocument, to aci: String) async -> MessageSendFailure? {
        do throws(MessageSendFailure) {
            try await submit(document, timestamp: nextTimestamp(), to: aci)
            return nil
        } catch {
            return error
        }
    }

    /// `acis` lowercased, first occurrence kept.
    static func unique(_ acis: [String]) -> [String] {
        var seen = Set<String>()
        return acis.map { $0.lowercased() }.filter { seen.insert($0).inserted }
    }
}
