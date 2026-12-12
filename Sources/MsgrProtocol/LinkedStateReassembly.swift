import Foundation

/// The CONSUMER reassembly algorithm docs/linked-initial-state.md publishes (MSGR-32.13-IOS), as a pure value: it
/// turns the `snapshotChunk` documents of one response into the snapshot's bytes, in memory only.
///
/// 1. A chunk of a response already completed or superseded is ignored (replay-safe).
/// 2. Responses are ordered by (`timestamp`, `snapshotId`): a chunk of a NEWER response than the one being assembled
///    drops the older partial one (a re-request supersedes it); a chunk of an older one is ignored — also once
///    nothing is in progress: a chunk at or below the newest COMPLETED response is ignored, so a late older response
///    never re-imports over a newer one.
/// 3. A chunk whose `total` differs from its response's first chunk is ignored; a repeated `index` is ignored.
/// 4. The response completes exactly when indices `0 ..< total` are all present; the bytes are concatenated in index
///    order. Whether they decode is the decoder's business, and a response is closed either way (a re-request carries
///    a fresh `snapshotId`).
///
/// Nothing is written to disk and nothing logs.
struct LinkedStateReassembly: Sendable {
    /// One completed response.
    struct Completed: Equatable, Sendable {
        let snapshotId: String
        let timestamp: Int64
        let bytes: Data
    }

    private struct Partial {
        let snapshotId: String
        let timestamp: Int64
        let total: Int
        var parts: [Int: Data] = [:]
    }

    private var partial: Partial?
    private var closed: Set<String> = []
    /// The (`timestamp`, `snapshotId`) of the newest response that completed; nothing at or below it is assembled.
    private var newestCompleted: (Int64, String)?

    /// Takes one chunk; returns the response when this chunk completed it (exactly once per response).
    mutating func accept(_ chunk: ContentDocument.SnapshotChunk) -> Completed? {
        guard !closed.contains(chunk.snapshotId) else { return nil }
        if let newest = newestCompleted, (chunk.timestamp, chunk.snapshotId) <= newest {
            return nil
        }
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
        newestCompleted = (current.timestamp, current.snapshotId)
        let bytes = (0 ..< current.total).reduce(into: Data()) { joined, index in
            joined += current.parts[index] ?? Data()
        }
        return Completed(snapshotId: current.snapshotId, timestamp: current.timestamp, bytes: bytes)
    }

    /// The chunks received so far for the response being assembled, and its total; nil when none is in progress.
    var progress: (received: Int, total: Int)? {
        partial.map { ($0.parts.count, $0.total) }
    }
}
