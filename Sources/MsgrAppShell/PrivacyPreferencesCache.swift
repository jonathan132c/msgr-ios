import Foundation
import MsgrCore
import MsgrSettingsFeature
import MsgrStorage

/// The process's view of the persisted Privacy preferences (MSGR-4.8-IOS): read from the encrypted store's
/// `preferences` row once, kept in memory, and updated on every save the Privacy screen makes, so `MessageSender`'s
/// synchronous `@Sendable` reader (`current()`) sees a change on its very next send without touching the database.
///
/// `current()` never throws: while the store is unreadable (the device is locked, the open failed, the row is corrupt)
/// it answers `unreadableFallback` WITHOUT caching it, so the next call retries. `stored()` is the same read but nil on
/// failure, for callers that must not mistake an unreadable store for the defaults (the app lock).
///
/// `@unchecked Sendable` because the lock guards the one mutable slot, the same precedent as `LaunchDatabase`.
final class PrivacyPreferencesCache: PrivacyPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let database: LaunchDatabase
    private let attachmentFiles: any AttachmentFileRemoving
    private var cached: PrivacyPreferences?
    /// The stored "In-app sounds" choice once read or saved (MSGR-20.5-IOS); nil until then.
    private var cachedInAppSounds: Bool?

    /// What `current()` answers while the stored choice cannot be read: `.defaults` with read receipts, typing
    /// indicators and link previews (MSGR-5.13-IOS: no metadata fetch) OFF. All are opt-out privacy settings, so a
    /// choice the store cannot show must never turn them back on.
    static let unreadableFallback: PrivacyPreferences = {
        var fallback = PrivacyPreferences.defaults
        fallback.readReceipts = false
        fallback.typingIndicators = false
        fallback.linkPreviews = false
        fallback.stories = false
        return fallback
    }()

    init(database: LaunchDatabase, attachmentFiles: any AttachmentFileRemoving = NoAttachmentFiles()) {
        self.database = database
        self.attachmentFiles = attachmentFiles
    }

    /// The preferences the messaging layer obeys; `unreadableFallback` while the store cannot be read.
    func current() -> PrivacyPreferences {
        stored() ?? Self.unreadableFallback
    }

    /// The stored preferences, or nil while the store cannot be read.
    func stored() -> PrivacyPreferences? {
        try? load()
    }

    /// MSGR-32.8-IOS: drops what the cache remembers (the preferences and the In-app sounds choice), so an unlinked
    /// device's next read starts from its store, never from the erased account's memory.
    func forget() {
        lock.lock()
        defer { lock.unlock() }
        cached = nil
        cachedInAppSounds = nil
    }

    /// Whether the cache holds the preferences or the In-app sounds choice in memory (for the wipe's tests).
    var remembersAnything: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cached != nil || cachedInAppSounds != nil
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

    /// Content-free signal (MSGR-33.7-IOS) that a successful save changed Block screenshots; posted with this cache as
    /// its `object` so only the hub built over this cache reacts (the `messagePreviewsChanged` precedent, scoped).
    static let blockScreenshotsChanged = Notification.Name("msgr.block-screenshots-changed")

    func save(_ preferences: PrivacyPreferences) throws {
        let screenshotsChanged = try persist(preferences)
        // After the lock is released: an observer may read this cache at once.
        if screenshotsChanged {
            NotificationCenter.default.post(name: Self.blockScreenshotsChanged, object: self)
        }
    }

    /// Writes `preferences` and caches them; true when Block screenshots differs from the cached value (or nothing was
    /// cached yet), which is the only change the primary device's published screenshot flag follows.
    private func persist(_ preferences: PrivacyPreferences) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let previous = cached
        try PreferencesStore(database: database.database(), attachmentFiles: attachmentFiles).write(preferences)
        cached = preferences
        return previous?.blockScreenshots != preferences.blockScreenshots
    }

    func loadDiscoverabilityChoice() throws -> FindByNumber? {
        try PreferencesStore(database: database.database()).discoverabilityChoice()
    }

    func saveDiscoverabilityChoice(_ value: FindByNumber) throws {
        lock.lock()
        defer { lock.unlock() }
        let store = try PreferencesStore(database: database.database())
        try store.writeDiscoverabilityChoice(value)
        if var cached {
            cached.findByNumber = value
            self.cached = cached
        }
    }

    /// The server confirmed "Who can find me by number" (MSGR-2.9-IOS). The cached preferences are unchanged (the sync
    /// flag is not part of them).
    func markDiscoverabilitySynced(_ value: FindByNumber) throws {
        try PreferencesStore(database: database.database()).markDiscoverabilitySynced(value)
    }
}

/// "Show message text" (MSGR-4.10-IOS): its own column, read from the store every time (not cached: delivery reads it
/// off the main actor once per notification, and only the Notifications screen writes it).
extension PrivacyPreferencesCache: MessagePreviewStoring {
    /// Content-free invalidation of visible/suspended foreground previews when the owner changes the setting.
    static let messagePreviewsChanged = Notification.Name("msgr.message-previews-changed")

    func loadMessagePreviews() throws -> Bool {
        try PreferencesStore(database: database.database()).readMessagePreviews()
    }

    func saveMessagePreviews(_ isOn: Bool) throws {
        try PreferencesStore(database: database.database()).writeMessagePreviews(isOn)
        NotificationCenter.default.post(name: Self.messagePreviewsChanged, object: nil)
    }

    /// The stored choice, or nil while the store cannot be read — which a notification treats as OFF (fail closed:
    /// an unreadable store during a push wake is exactly when the text must stay hidden).
    func storedMessagePreviews() -> Bool? {
        try? loadMessagePreviews()
    }
}

/// "In-app sounds" (MSGR-20.5-IOS): its own column, read from the store ONCE and then kept in memory, updated by every
/// save. The cue gate asks at every cue (an accepted send, an admitted incoming cue), so no cue waits on the shared
/// serial database queue, and only this cache's `saveInAppSounds` writes the column, so a change still applies to the
/// very next cue without a relaunch. An unreadable store is never remembered: the next read retries.
extension PrivacyPreferencesCache: InAppSoundsRemembering {
    func loadInAppSounds() throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let cachedInAppSounds {
            return cachedInAppSounds
        }
        let isOn = try PreferencesStore(database: database.database()).readInAppSounds()
        cachedInAppSounds = isOn
        return isOn
    }

    func saveInAppSounds(_ isOn: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        try PreferencesStore(database: database.database()).writeInAppSounds(isOn)
        cachedInAppSounds = isOn
    }

    func rememberedInAppSounds() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return cachedInAppSounds
    }
}
