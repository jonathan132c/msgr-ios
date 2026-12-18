import Foundation
import MsgrCore
import MsgrSecurity
import Observation

/// The Privacy screen's state (MSGR-4.8-IOS), macOS-buildable so every behaviour is pinned by `swift test`.
///
/// Invariants:
/// - Every switch and the number visibility save through `PrivacyPreferencesStoring` the moment they change; a save
///   that fails reverts the value on screen and sets `failure`, so the screen never shows a choice that is not stored.
/// - App lock routes through `AppLockController.setEnabled`: turning it off needs a successful device-owner
///   authentication, turning it on needs a device that can authenticate; a refusal leaves the switch where it was.
/// - The registration-lock PIN is typed twice into `pinEntry` / `pinConfirmation`; a mismatch, or anything
///   `RegistrationLockPin` rejects (fewer than 6 digits), is refused before any network call. Both strings are cleared
///   on submit and on dismiss; the PIN is never stored, saved or logged. `registrationLockOn` changes only after the
///   server answered 2xx, so the row reads the server's answer.
/// - Who can find me by number (MSGR-2.9-IOS) is saved locally first, then sent through `DiscoverabilitySetting`; it is
///   acknowledged by the shared shell coordinator only after the server answered 2xx. A
///   failed send keeps the local choice and says it will be sent later — the shell re-sends an unsynced choice on the
///   next foreground. It never touches Who can see my number.
/// - In-app sounds (MSGR-20.5-IOS) saves through its own `InAppSoundsStoring` the moment it changes, like a switch: a
///   failed save reverts it and sets `.couldNotSave`. An unreadable stored choice reads Off (the cue gate is silent
///   then too) without failing the screen's load. Without the seam the row is not shown.
/// - MSGR-32.15-IOS: `accountMode` (required, no default) is the one gate input: `sections` come from
///   `SettingsRowBuilder`, and on a linked device the registration-lock entry points refuse, so a stale view or an
///   accessibility action cannot open the PIN sheet or reach the server.
@MainActor
@Observable
public final class PrivacySettingsModel {
    /// MSGR-32.15-IOS: whose account authority this device holds (the shell maps its `AccountMode` to it).
    public let accountMode: SettingsAccountMode
    public internal(set) var hasDiscoverabilityChoice = false // internal(set): PrivacySettingsModel+Reload
    public internal(set) var preferences: PrivacyPreferences
    /// The account facts the rows show; the username changes when the Username screen confirms or deletes one.
    public private(set) var account: AccountSummary
    /// The last failed action, shown under the screen's header (screen-level) or in the PIN sheet (PIN failures).
    public internal(set) var failure: Failure?

    /// Whether the Who can see my number picker is up.
    public var isPickingVisibility = false
    /// Whether the Who can find me by number picker is up (MSGR-2.9-IOS).
    public var isPickingFindByNumber = false
    /// Whether the registration-lock options (change PIN / turn off) are up.
    public var isChoosingRegistrationLockAction = false
    /// Whether the PIN sheet is up.
    public var isEditingPin = false
    /// The PIN, typed once.
    public var pinEntry = ""
    /// The PIN, typed again.
    public var pinConfirmation = ""
    /// Whether a registration-lock request is in flight.
    public private(set) var isSubmittingPin = false
    /// MSGR-20.5-IOS: whether the in-app message cues play ("In-app sounds").
    public private(set) var inAppSoundsOn = true
    /// MSGR-9.7-IOS: the server-verified time of the last stored backup (`GET /backups/info`), nil until read
    /// (`refreshBackupInfo`, PrivacySettingsModel+Refresh.swift).
    public internal(set) var backupLastVerified: Date?

    @ObservationIgnored let store: any PrivacyPreferencesStoring
    @ObservationIgnored private let registrationLock: any RegistrationLockSetting
    @ObservationIgnored private let appLock: AppLockController?
    @ObservationIgnored private let discoverability: (any DiscoverabilitySetting)?
    @ObservationIgnored let deviceListing: (any DeviceListing)?
    /// The stored preferences could not be read: `preferences` is the fail-closed fallback (Stories Off), which must
    /// never be written back — a whole-struct save would store Stories Off and clear every story.
    @ObservationIgnored var loadFailed = false
    @ObservationIgnored private let inAppSounds: (any InAppSoundsStoring)?
    @ObservationIgnored let backupInfo: (any BackupInfoReading)?
    @ObservationIgnored private let screenshotFlag: (any ScreenshotFlagPublishing)?
    @ObservationIgnored private let now: @Sendable () -> Date

    /// `appLock` is the shell's one controller (nil: the switch just stores the preference, as in previews);
    /// `discoverability` sends Who can find me by number (nil: stored only, as in previews and UI tests);
    /// `deviceListing` (MSGR-7.3-IOS) is where the Linked devices row reads its count (nil: the row keeps `account`'s);
    /// `inAppSounds` (MSGR-20.5-IOS) stores In-app sounds (nil: the row is not shown); `backupInfo` (MSGR-9.7-IOS)
    /// reads the last verified backup for the Secure backups row, its relative time measured from `now`;
    /// `screenshotFlag` (MSGR-33.7-IOS) is told after Block screenshots was stored (nil: previews and UI tests).
    /// `accountMode` (MSGR-32.15-IOS) decides which account-level rows exist; it has no default.
    public init(
        accountMode: SettingsAccountMode,
        store: any PrivacyPreferencesStoring,
        registrationLock: any RegistrationLockSetting,
        appLock: AppLockController?,
        account: AccountSummary = .unknown,
        discoverability: (any DiscoverabilitySetting)? = nil,
        deviceListing: (any DeviceListing)? = nil,
        inAppSounds: (any InAppSoundsStoring)? = nil,
        backupInfo: (any BackupInfoReading)? = nil,
        screenshotFlag: (any ScreenshotFlagPublishing)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.accountMode = accountMode
        self.backupInfo = backupInfo
        self.screenshotFlag = screenshotFlag
        self.now = now
        self.store = store
        self.registrationLock = registrationLock
        self.appLock = appLock
        self.discoverability = discoverability
        self.account = account
        self.deviceListing = deviceListing
        self.inAppSounds = inAppSounds
        if let inAppSounds {
            inAppSoundsOn = (try? inAppSounds.loadInAppSounds()) ?? false
        }
        do {
            preferences = try store.load()
            hasDiscoverabilityChoice = try store.loadDiscoverabilityChoice() != nil
        } catch {
            preferences = .defaults
            preferences.stories = false
            failure = .couldNotLoad
            loadFailed = true
        }
    }

    /// The four sections and fourteen rows the screen draws.
    public var sections: [PrivacySection] {
        SettingsRowBuilder.sections(
            preferences: preferences, account: account, mode: accountMode,
            hasDiscoverabilityChoice: hasDiscoverabilityChoice, backupLastVerified: backupLastVerified, now: now()
        )
    }

    /// MSGR-32.15-IOS: the Change number and Delete account rows after the Account section, through the gate.
    public var accountControlRows: [SettingsRowBuilder.AccountControlRow] {
        SettingsRowBuilder.accountControlRows(in: accountMode)
    }

    /// Whether the current PIN entries could be submitted (the button's enabled state).
    public var canSubmitPin: Bool {
        !isSubmittingPin && !pinEntry.isEmpty && !pinConfirmation.isEmpty
    }

    // MARK: Switches

    public func setReadReceipts(_ isOn: Bool) {
        update { $0.readReceipts = isOn }
    }

    public func setTypingIndicators(_ isOn: Bool) {
        update { $0.typingIndicators = isOn }
    }

    /// "Generate link previews" (MSGR-5.13-IOS): whether the composer builds link-preview cards at all.
    public func setLinkPreviews(_ isOn: Bool) {
        update { $0.linkPreviews = isOn }
    }

    public func setStories(_ isOn: Bool) {
        update { $0.stories = isOn }
    }

    /// Stores Block screenshots, then (MSGR-33.7-IOS) tells the `ScreenshotFlagPublishing` seam, but only after the
    /// store accepted the change: a reverted save publishes nothing, so the relay never learns a value the setting does
    /// not hold.
    public func setBlockScreenshots(_ isOn: Bool) {
        if update({ $0.blockScreenshots = isOn }) {
            screenshotFlag?.publish()
        }
    }

    public func setAlwaysRelayCalls(_ isOn: Bool) {
        update { $0.alwaysRelayCalls = isOn }
    }

    public func setNumberVisibility(_ visibility: NumberVisibility) {
        update { $0.numberVisibility = visibility }
    }

    /// Who can find me by number (MSGR-2.9-IOS): stored at once, then sent; synced only after a 2xx. True when the
    /// server confirmed it (or nothing needed sending).
    @discardableResult
    public func setFindByNumber(_ value: FindByNumber) async -> Bool {
        do {
            try store.saveDiscoverabilityChoice(value)
            preferences.findByNumber = value
            hasDiscoverabilityChoice = true
            if failure == .couldNotSave || failure == .couldNotLoad {
                failure = nil
            }
        } catch {
            failure = .couldNotSave
            return false
        }
        guard let discoverability else { return true }
        do {
            try await discoverability.set(byNumber: value.isDiscoverable)
        } catch {
            failure = .discoverabilityPending
            return false
        }
        if failure == .discoverabilityPending {
            failure = nil
        }
        return true
    }

    /// Turns App lock on or off through the shell's controller, then stores what the controller settled on.
    public func setAppLock(_ isOn: Bool) async {
        let settled = await appLock?.setEnabled(isOn) ?? isOn
        guard settled != preferences.appLock else { return }
        update { $0.appLock = settled }
    }

    /// The Disappearing messages screen, opened from Default timer for new chats, picked `seconds` (0 = Off,
    /// MSGR-5.3-IOS): stored as `defaultTimerSeconds`, the timer every conversation created from now on starts with.
    /// Throws `DefaultTimerNotSaved` when the store refused it (the row keeps the previous value), so that screen can
    /// put its selection back.
    public func setDefaultTimer(_ seconds: Int) throws {
        let value = DisappearingTimer.normalized(seconds)
        update { $0.defaultTimerSeconds = value }
        guard preferences.defaultTimerSeconds == value else { throw DefaultTimerNotSaved() }
    }

    /// The Username screen confirmed (or deleted, nil) the account's username: the Username row follows.
    public func setUsername(_ username: Username?) {
        account = AccountSummary(
            username: username?.value,
            linkedDevices: account.linkedDevices,
            backupState: account.backupState
        )
    }

    /// Secure-backup setup (MSGR-9.3-IOS) finished as `state`: the Secure backups row follows. Setup reports only
    /// `.pendingFirstBackup`; `.on` comes from MSGR-9.4-IOS's first upload.
    public func setBackupState(_ state: BackupState) {
        if state != .on {
            backupLastVerified = nil
        }
        account = AccountSummary(
            username: account.username,
            linkedDevices: account.linkedDevices,
            backupState: state
        )
    }

    /// The account now has `count` devices, this phone included (MSGR-7.3-IOS): the Linked devices row reads
    /// "`count` of 5".
    public func setLinkedDevices(count: Int) {
        account = AccountSummary(
            username: account.username,
            linkedDevices: LinkedDeviceCount(linked: count, limit: LinkedDevicesModel.limit),
            backupState: account.backupState
        )
    }

    // MARK: Registration lock

    /// The row was tapped: when the lock is on, offer Change PIN / Turn off; when off, open the PIN sheet.
    public func registrationLockTapped() {
        guard registrationLockAllowed else { return }
        if preferences.registrationLockOn {
            isChoosingRegistrationLockAction = true
        } else {
            beginPinEntry()
        }
    }

    /// Opens the PIN sheet with both fields empty.
    public func beginPinEntry() {
        guard registrationLockAllowed else { return }
        clearPinEntries()
        if failure?.isPinFailure == true {
            failure = nil
        }
        isEditingPin = true
    }

    /// The sheet went away (Cancel, swipe): the PIN strings are dropped.
    public func endPinEntry() {
        clearPinEntries()
        isEditingPin = false
    }

    /// Sets the PIN when both entries match and form a valid PIN; returns whether the server set it. Both entries are
    /// cleared before the request, whatever the outcome.
    @discardableResult
    public func submitPin() async -> Bool {
        guard registrationLockAllowed, !isSubmittingPin else { return false }
        let entry = pinEntry
        let confirmation = pinConfirmation
        clearPinEntries()
        guard entry == confirmation else {
            failure = .pinMismatch
            return false
        }
        guard let pin = RegistrationLockPin(entry) else {
            failure = .pinTooShort
            return false
        }
        isSubmittingPin = true
        defer { isSubmittingPin = false }
        do {
            try await registrationLock.set(pin: pin)
        } catch {
            failure = .couldNotSetPin
            return false
        }
        failure = nil
        isEditingPin = false
        update { $0.registrationLockOn = true }
        return true
    }

    /// Clears the registration lock on the server; the row reads Off only after it answered 2xx.
    @discardableResult
    public func clearRegistrationLock() async -> Bool {
        guard registrationLockAllowed, !isSubmittingPin else { return false }
        isSubmittingPin = true
        defer { isSubmittingPin = false }
        do {
            try await registrationLock.clear()
        } catch {
            failure = .couldNotClearPin
            return false
        }
        failure = nil
        update { $0.registrationLockOn = false }
        return true
    }

    // MARK: Private

    /// MSGR-32.15-IOS: the registration lock exists only where `SettingsRowBuilder` allows it.
    private var registrationLockAllowed: Bool {
        SettingsRowBuilder.allows(.registrationLock, in: accountMode)
    }

    private func clearPinEntries() {
        pinEntry = ""
        pinConfirmation = ""
    }

    /// Applies `change`, saves, and reverts on a failed save. After a failed load nothing is saved: the fallback is not
    /// what is stored, so the change is refused and the screen keeps saying it could not read the settings.
    /// True only when the change was actually stored.
    @discardableResult
    private func update(_ change: (inout PrivacyPreferences) -> Void) -> Bool {
        let previous = preferences
        var next = preferences
        change(&next)
        guard next != previous else { return false }
        guard !loadFailed else {
            failure = .couldNotLoad
            return false
        }
        preferences = next
        do {
            try store.save(next)
            if failure == .couldNotSave || failure == .couldNotLoad {
                failure = nil
            }
            return true
        } catch {
            preferences = previous
            failure = .couldNotSave
            return false
        }
    }
}

/// MSGR-20.5-IOS: the In-app sounds switch, kept in this file so it can set the model's private state.
public extension PrivacySettingsModel {
    /// Whether the In-app sounds row is shown: only where a store was wired.
    var showsInAppSounds: Bool {
        inAppSounds != nil
    }

    /// The In-app sounds row the screen draws after the Messages section.
    var inAppSoundsRow: InAppSoundsRow {
        PrivacyRowPresenter.inAppSounds(isOn: inAppSoundsOn)
    }

    /// Stored at once through its own seam; a failed save reverts the switch and sets `.couldNotSave`.
    func setInAppSounds(_ isOn: Bool) {
        guard let inAppSounds, isOn != inAppSoundsOn else { return }
        let previous = inAppSoundsOn
        inAppSoundsOn = isOn
        do {
            try inAppSounds.saveInAppSounds(isOn)
            if failure == .couldNotSave {
                failure = nil
            }
        } catch {
            inAppSoundsOn = previous
            failure = .couldNotSave
        }
    }
}

/// `PrivacySettingsModel.setDefaultTimer` could not store the timer (the model's `failure` says so on screen).
public struct DefaultTimerNotSaved: Error, Equatable, Sendable {
    public init() {}
}
