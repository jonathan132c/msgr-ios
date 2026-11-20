import MsgrCore

/// Where the Privacy screen loads and saves its preferences. The app shell fills it with the encrypted store's
/// `preferences` row behind its in-memory cache (so `MessageSender` sees a change on its next send); tests use an
/// in-memory fake. This target links no MsgrStorage, so persistence is reached only through this seam.
public protocol PrivacyPreferencesStoring: Sendable {
    /// The stored preferences.
    func load() throws -> PrivacyPreferences
    /// Replaces the stored preferences.
    func save(_ preferences: PrivacyPreferences) throws
    /// Nil until a choice is known on this device.
    func loadDiscoverabilityChoice() throws -> FindByNumber?
    /// Persist an explicit picker action, including a selection equal to the local default.
    func saveDiscoverabilityChoice(_ value: FindByNumber) throws
    /// The server confirmed "Who can find me by number" as `value` (MSGR-2.9-IOS), so it is not re-sent. The default
    /// does nothing (a store without a sync flag re-sends nothing on its own).
    func markDiscoverabilitySynced(_ value: FindByNumber) throws
}

public extension PrivacyPreferencesStoring {
    func markDiscoverabilitySynced(_: FindByNumber) throws {}
    func loadDiscoverabilityChoice() throws -> FindByNumber? {
        try load().findByNumber
    }

    func saveDiscoverabilityChoice(_ value: FindByNumber) throws {
        var preferences = try load()
        preferences.findByNumber = value
        try save(preferences)
    }
}

/// Where the Notifications screen loads and saves "Show message text" (MSGR-4.10-IOS). The app shell fills it with the
/// encrypted store's `preferences.message_previews` column, which only this setting writes (so the Privacy screen's
/// own saves can never put back a stale value); tests use an in-memory fake.
public protocol MessagePreviewStoring: Sendable {
    /// Whether notifications may show the message's text.
    func loadMessagePreviews() throws -> Bool
    /// Stores the choice.
    func saveMessagePreviews(_ isOn: Bool) throws
}

/// Where the Privacy screen loads and saves "In-app sounds" (MSGR-20.5-IOS). The app shell fills it with the encrypted
/// store's `preferences.in_app_sounds` column, which only this setting writes (so the Privacy screen's own saves can
/// never put back a stale value) and which the shell's cue gate reads at every cue; tests use an in-memory fake.
public protocol InAppSoundsStoring: Sendable {
    /// Whether the in-app message cues play while the app is open.
    func loadInAppSounds() throws -> Bool
    /// Stores the choice.
    func saveInAppSounds(_ isOn: Bool) throws
}

/// Tells the server whether contact discovery may match this account by its number (`PUT /accounts/discoverability
/// {byNumber}`, MSGR-2.3-SERVER; MSGR-2.9-IOS). The live shell serializes this with foreground retries. It never sends
/// a number.
public protocol DiscoverabilitySetting: Sendable {
    func set(byNumber: Bool) async throws
}

/// Sets and clears the account's registration-lock PIN on the server (`PUT` / `DELETE /accounts/registration-lock`,
/// MSGR-1.4-SERVER). The live one is `ClientRegistrationLock`. An implementation never stores or logs the PIN.
public protocol RegistrationLockSetting: Sendable {
    func set(pin: RegistrationLockPin) async throws
    func clear() async throws
}

/// How many devices are linked to the account, out of how many it may have.
public struct LinkedDeviceCount: Equatable, Sendable {
    public let linked: Int
    public let limit: Int

    public init(linked: Int, limit: Int) {
        self.linked = linked
        self.limit = limit
    }
}

/// The account facts the Privacy screen shows but other screens own: the username (MSGR-4.9-IOS: the live shell reads
/// the stored one, and the Username screen updates it through `PrivacySettingsModel.setUsername`), linked devices
/// (MSGR-7.3-IOS) and secure backups (MSGR-9.3-IOS: the stored `BackupState`, updated by the setup flow through
/// `PrivacySettingsModel.setBackupState`). The rows show honest values (None / Off / Pending first backup); only the
/// DEBUG fixture carries the artboard's.
public struct AccountSummary: Equatable, Sendable {
    public let username: String?
    public let linkedDevices: LinkedDeviceCount?
    public let backupState: BackupState

    public init(username: String?, linkedDevices: LinkedDeviceCount?, backupState: BackupState) {
        self.username = username
        self.linkedDevices = linkedDevices
        self.backupState = backupState
    }

    /// The pre-MSGR-9.3-IOS form: `backupsOn` maps to `.on` / `.off`.
    public init(username: String?, linkedDevices: LinkedDeviceCount?, backupsOn: Bool) {
        self.init(username: username, linkedDevices: linkedDevices, backupState: backupsOn ? .on : .off)
    }

    /// Whether at least one backup was uploaded (never true for a setup still waiting for its first upload).
    public var backupsOn: Bool {
        backupState == .on
    }

    /// Nothing known yet: no username, no linked devices, backups off.
    public static let unknown = AccountSummary(username: nil, linkedDevices: nil, backupState: .off)
}
