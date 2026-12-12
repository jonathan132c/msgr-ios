import Foundation
@testable import MsgrProtocol

/// The CONSUMER algorithm docs/linked-initial-state.md publishes for MSGR-12.7-DESKTOP, written test-side: an
/// independent copy the MSGR-7.4-IOS convergence and flow tests reassemble the phone's real chunks with. Since
/// MSGR-32.13-IOS the linked iPad ships its own implementation (`Sources/MsgrProtocol/LinkedStateReassembly.swift`),
/// pinned by LinkedStateImporterOrderTests; this copy deliberately stays separate so the producer proofs never depend
/// on the consumer under test.
///
/// 1. A chunk of a response already completed or superseded is ignored (replay-safe).
/// 2. Responses are ordered by (`timestamp`, `snapshotId`): a chunk of a NEWER response than the one being assembled
///    drops the older partial one (a re-request supersedes it); a chunk of an older one is ignored.
/// 3. A chunk whose `total` differs from its response's first chunk is ignored; a repeated `index` is ignored.
/// 4. The response completes exactly when indices `0 ..< total` are all present: the bytes are concatenated in index
///    order and decoded (`LinkedStateSnapshot.decode`). Bytes that do not decode complete nothing and apply nothing.
struct LinkedStateReassembler {
    private struct Partial {
        let snapshotId: String
        let timestamp: Int64
        let total: Int
        var parts: [Int: Data] = [:]
    }

    private var partial: Partial?
    private var closed: Set<String> = []
    /// Every snapshot this reassembler completed, in order.
    private(set) var completed: [LinkedStateSnapshot] = []

    /// Takes one chunk; returns the snapshot when this chunk completed its response (exactly once per response).
    mutating func accept(_ chunk: ContentDocument.SnapshotChunk) -> LinkedStateSnapshot? {
        guard !closed.contains(chunk.snapshotId) else { return nil }
        if let current = partial, current.snapshotId != chunk.snapshotId {
            guard (chunk.timestamp, chunk.snapshotId) > (current.timestamp, current.snapshotId) else { return nil }
            closed.insert(current.snapshotId)
            partial = nil
        }
        var current = partial ?? Partial(snapshotId: chunk.snapshotId, timestamp: chunk.timestamp, total: chunk.total)
        guard chunk.total == current.total, current.parts[chunk.index] == nil else { return nil }
        current.parts[chunk.index] = chunk.data
        guard current.parts.count == current.total else {
            partial = current
            return nil
        }
        partial = nil
        closed.insert(current.snapshotId)
        let bytes = (0 ..< current.total)
            .reduce(into: Data()) { bytes, index in bytes += current.parts[index] ?? Data() }
        guard let snapshot = try? LinkedStateSnapshot.decode(bytes) else { return nil }
        completed.append(snapshot)
        return snapshot
    }

    /// Whether a response is being assembled and still misses an index.
    var isIncomplete: Bool {
        partial != nil
    }
}

/// The documented IMPORT step: merge a completed snapshot into the linked device's state by merge key, so a replayed
/// or repeated snapshot never duplicates a contact, group or conversation (the later snapshot's row wins).
struct LinkedStateImport {
    private(set) var contacts: [String: LinkedStateSnapshot.Contact] = [:]
    private(set) var groups: [String: LinkedStateSnapshot.Group] = [:]
    private(set) var conversations: [String: LinkedStateSnapshot.Conversation] = [:]
    private(set) var settings: LinkedStateSnapshot.Settings?

    mutating func apply(_ snapshot: LinkedStateSnapshot) {
        for contact in snapshot.contacts {
            contacts[contact.aci] = contact
        }
        for group in snapshot.groups {
            groups[group.groupId] = group
        }
        for conversation in snapshot.conversations {
            conversations[conversation.id] = conversation
        }
        settings = snapshot.settings
    }
}
