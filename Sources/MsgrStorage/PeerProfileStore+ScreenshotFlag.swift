import Foundation
import GRDB

/// MSGR-33.7-IOS: the peers' published "allows screenshots" flag for the screens whose rows are not built from an
/// observed snapshot that already carries it (Add members' candidates, Find contacts, Settings > Profile's own avatar
/// on a linked device). Reads only aci and the flag.
public extension PeerProfileStore {
    /// The lowercased acis among `acis` whose stored flag is true. An empty input performs no read; an invalid aci is
    /// `.invalidAci`. Batched below SQLite's variable limit within one read transaction.
    func screenshotsAllowedAcis(_ acis: [String]) throws(MsgrStorageError) -> Set<String> {
        let normalized = try Self.normalizedSorted(acis)
        guard !normalized.isEmpty else { return [] }
        return try read { db in try Self.fetchScreenshotsAllowed(db, normalized) }
    }

    /// `screenshotsAllowedAcis(acis)` now and after every committed change to it (GRDB `ValueObservation`, duplicates
    /// removed), so an open screen redraws the dot when a fetch changes a flag. An invalid aci is `.invalidAci`, thrown
    /// before anything is observed; a failed read ends the stream with `.readFailed`; cancelling its consumer stops it.
    func screenshotsAllowedAcisUpdates(
        _ acis: [String]
    ) throws(MsgrStorageError) -> AsyncThrowingStream<Set<String>, any Error> {
        let normalized = try Self.normalizedSorted(acis)
        return database.observedUpdates(label: "msgr.storage.screenshot-flag-observation") { db in
            try Self.fetchScreenshotsAllowed(db, normalized)
        }
    }

    /// One aci's stored flag, observed like `screenshotsAllowedAcisUpdates` (a linked device's own avatar).
    func screenshotsAllowedUpdates(aci: String) throws(MsgrStorageError) -> AsyncThrowingStream<Bool, any Error> {
        let normalized = try Self.normalized(aci)
        return database.observedUpdates(label: "msgr.storage.screenshot-flag-observation") { db in
            try !Self.fetchScreenshotsAllowed(db, [normalized]).isEmpty
        }
    }
}

public extension PreferencesStore {
    /// MSGR-33.7-IOS: whether this phone allows screenshots (its stored Block screenshots is off) now and after every
    /// committed change to it, duplicates removed — the primary's own avatar. A missing row or value is false.
    func screenshotsAllowedUpdates() -> AsyncThrowingStream<Bool, any Error> {
        database.observedUpdates(label: "msgr.storage.block-screenshots-observation") { db in
            try Bool.fetchOne(db, sql: "SELECT block_screenshots = 0 FROM preferences WHERE id = 1") ?? false
        }
    }
}

extension PeerProfileStore {
    static func normalizedSorted(_ acis: [String]) throws(MsgrStorageError) -> [String] {
        var unique = Set<String>()
        for aci in acis {
            try unique.insert(normalized(aci))
        }
        return unique.sorted()
    }

    static func fetchScreenshotsAllowed(_ db: Database, _ normalized: [String]) throws -> Set<String> {
        let batchSize = 500
        var allowed = Set<String>()
        for start in stride(from: 0, to: normalized.count, by: batchSize) {
            let batch = normalized[start ..< min(start + batchSize, normalized.count)]
            let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let found = try String.fetchAll(
                db,
                sql: "SELECT aci FROM peer_profiles WHERE aci IN (\(marks)) AND screenshots_allowed = 1",
                arguments: StatementArguments(batch)
            )
            allowed.formUnion(found)
        }
        return allowed
    }
}

extension MsgrDatabase {
    /// `fetch` now and after every committed change to what it read (GRDB `ValueObservation`, duplicates removed), from
    /// any writer on any thread; only the newest pending value is kept for a slow consumer. A failed read ends the
    /// stream with `.readFailed`; cancelling the consuming task stops the observation.
    func observedUpdates<Value: Equatable & Sendable>(
        label: String,
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncThrowingStream<Value, any Error> {
        let observation = ValueObservation.tracking(fetch).removeDuplicates()
        let queue = queue
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: DispatchQueue(label: label)),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { continuation.yield($0) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}
