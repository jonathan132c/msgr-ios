import Foundation
import MsgrCore
import MsgrSettingsFeature
import MsgrStorage

/// The process's view of the persisted Privacy preferences (MSGR-4.8-IOS): read from the encrypted store's
/// `preferences` row once, kept in memory, and updated on every save the Privacy screen makes, so `MessageSender`'s
/// synchronous `@Sendable` reader (`current()`) sees a change on its very next send without touching the database.
///
/// `current()` never throws: while the store is unreadable (the device is locked, the open failed) it answers
/// `.defaults` WITHOUT caching it, so the next call retries. `stored()` is the same read but nil on failure, for
/// callers that must not mistake an unreadable store for the defaults (the app lock).
///
/// `@unchecked Sendable` because the lock guards the one mutable slot, the same precedent as `LaunchDatabase`.
final class PrivacyPreferencesCache: PrivacyPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let database: LaunchDatabase
    private var cached: PrivacyPreferences?

    init(database: LaunchDatabase) {
        self.database = database
    }

    /// The preferences the messaging layer obeys; `.defaults` while the store cannot be read.
    func current() -> PrivacyPreferences {
        stored() ?? .defaults
    }

    /// The stored preferences, or nil while the store cannot be read.
    func stored() -> PrivacyPreferences? {
        try? load()
    }

    func load() throws -> PrivacyPreferences {
        // Explicit lock/unlock rather than `NSLock.withLock` with a typed-throws closure: Swift 6.3's
        // LifetimeDependenceDiagnostics pass crashes on that reabstraction thunk.
        lock.lock()
        defer { lock.unlock() }
        if let cached {
            return cached
        }
        let preferences = try PreferencesStore(database: database.database()).read()
        cached = preferences
        return preferences
    }

    func save(_ preferences: PrivacyPreferences) throws {
        lock.lock()
        defer { lock.unlock() }
        try PreferencesStore(database: database.database()).write(preferences)
        cached = preferences
    }
}
