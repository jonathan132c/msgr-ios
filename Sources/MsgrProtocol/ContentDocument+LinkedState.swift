import Foundation

/// The linked-device initial state's transport documents (MSGR-7.4-IOS, docs/linked-initial-state.md):
///
/// - `{"v":1,"kind":"snapshotRequest","timestamp":<ms>}` — a linked device asks the primary for the state.
/// - `{"v":1,"kind":"snapshotChunk","timestamp":<ms>,"snapshotId":"<lowercase uuid>","index":<n>,"total":<n>,
///   "data":"<base64>"}` — one consecutive byte range of the canonical `msgr-linked-initial-state-v1` document.
///
/// Both travel ONLY inside an own-account envelope of type `sync` (LibSignalClient ciphertext), and a receiver honours
/// them nowhere else; a client that predates them decodes either to `.unsupported`.
public extension ContentDocument {
    /// One chunk of one snapshot response.
    ///
    /// Invariants (checked by the failable init, so a decoded chunk always holds them):
    /// - `snapshotId` is a lowercase UUID; every chunk of one response carries the same one, and a new response (a
    ///   re-request) always carries a fresh one, so a consumer never mixes two responses.
    /// - `0 <= index < total <= maxChunks`: `total` is the bounded completion marker — the response is complete
    ///   exactly when indices `0 ..< total` of one `snapshotId` are all present.
    /// - `data` holds 1 ... `maxDataBytes` bytes; chunks are consecutive byte ranges of the snapshot in index order.
    struct SnapshotChunk: Equatable, Sendable {
        /// The largest `data` one chunk carries: 32 KiB, far under the relay's 256 KiB per-envelope content cap
        /// (msgr-server `MAX_CONTENT_BYTES`) once base64, the document and the 160-byte padding are added.
        public static let maxDataBytes = 32 * 1024
        /// The most chunks one response may have (so a snapshot is at most 32 MiB).
        public static let maxChunks = 1024

        public let timestamp: Int64
        public let snapshotId: String
        public let index: Int
        public let total: Int
        public let data: Data

        /// Nil when any invariant above does not hold.
        public init?(timestamp: Int64, snapshotId: String, index: Int, total: Int, data: Data) {
            guard let uuid = UUID(uuidString: snapshotId), uuid.uuidString.lowercased() == snapshotId,
                  total >= 1, total <= Self.maxChunks, index >= 0, index < total,
                  !data.isEmpty, data.count <= Self.maxDataBytes
            else { return nil }
            self.timestamp = timestamp
            self.snapshotId = snapshotId
            self.index = index
            self.total = total
            self.data = data
        }
    }

    /// The byte ranges of `snapshot` as the chunks of one response named `snapshotId`, in index order. Nil when the
    /// snapshot is empty, `snapshotId` is not a lowercase UUID, or it would need more than `maxChunks` chunks.
    static func snapshotChunks(of snapshot: Data, snapshotId: String, timestamp: Int64) -> [SnapshotChunk]? {
        let size = SnapshotChunk.maxDataBytes
        let total = (snapshot.count + size - 1) / size
        guard total >= 1, total <= SnapshotChunk.maxChunks else { return nil }
        var chunks: [SnapshotChunk] = []
        for index in 0 ..< total {
            let start = snapshot.startIndex + index * size
            let end = min(start + size, snapshot.endIndex)
            guard let chunk = SnapshotChunk(
                timestamp: timestamp,
                snapshotId: snapshotId,
                index: index,
                total: total,
                data: Data(snapshot[start ..< end])
            ) else { return nil }
            chunks.append(chunk)
        }
        return chunks
    }
}

/// The linked-state fields of `ContentDocument.Wire`.
extension ContentDocument {
    static func setLinkedState(_ document: ContentDocument, on wire: inout Wire) {
        switch document {
        case let .snapshotRequest(timestamp):
            wire.kind = "snapshotRequest"
            wire.timestamp = timestamp
        case let .snapshotChunk(chunk):
            wire.kind = "snapshotChunk"
            wire.timestamp = chunk.timestamp
            wire.snapshotId = chunk.snapshotId
            wire.index = chunk.index
            wire.total = chunk.total
            wire.data = LenientString(chunk.data.base64EncodedString())
        default:
            break
        }
    }

    /// `wire`'s request or chunk when every field is present and in bounds; nil (so Unsupported) otherwise.
    static func linkedState(in wire: Wire) -> ContentDocument? {
        guard let timestamp = wire.timestamp else { return nil }
        if wire.kind == "snapshotRequest" {
            return .snapshotRequest(timestamp: timestamp)
        }
        guard let snapshotId = wire.snapshotId, let index = wire.index, let total = wire.total,
              let raw = wire.data?.value, let data = Data(base64Encoded: raw),
              let chunk = SnapshotChunk(
                  timestamp: timestamp,
                  snapshotId: snapshotId,
                  index: index,
                  total: total,
                  data: data
              )
        else { return nil }
        return .snapshotChunk(chunk)
    }
}
