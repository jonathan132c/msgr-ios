import Foundation
import MsgrAPI
import MsgrCore
import MsgrSecurity
@testable import MsgrSettingsFeature

/// An in-memory `PrivacyPreferencesStoring` that records every save and can be told to fail.
final class InMemoryPreferences: PrivacyPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PrivacyPreferences
    private var saves: [PrivacyPreferences] = []
    private var failing = false
    private var failingLoads = false

    init(_ preferences: PrivacyPreferences = .defaults) {
        stored = preferences
    }

    func failLoads() {
        lock.withLock { failingLoads = true }
    }

    var current: PrivacyPreferences {
        lock.withLock { stored }
    }

    var saved: [PrivacyPreferences] {
        lock.withLock { saves }
    }

    func failSaves() {
        lock.withLock { failing = true }
    }

    func load() throws -> PrivacyPreferences {
        try lock.withLock {
            if failingLoads {
                throw CocoaError(.fileReadUnknown)
            }
            return stored
        }
    }

    func save(_ preferences: PrivacyPreferences) throws {
        try lock.withLock {
            if failing {
                throw CocoaError(.fileWriteUnknown)
            }
            stored = preferences
            saves.append(preferences)
        }
    }
}

/// A `RegistrationLockSetting` that records calls (never the PIN beyond its count) and answers as scripted.
final class RecordingRegistrationLock: RegistrationLockSetting, @unchecked Sendable {
    private let lock = NSLock()
    private var sets = 0
    private var clears = 0
    private let fails: Bool

    init(fails: Bool = false) {
        self.fails = fails
    }

    var setCalls: Int {
        lock.withLock { sets }
    }

    var clearCalls: Int {
        lock.withLock { clears }
    }

    func set(pin _: RegistrationLockPin) async throws {
        try lock.withLock {
            sets += 1
            if fails {
                throw URLError(.notConnectedToInternet)
            }
        }
    }

    func clear() async throws {
        try lock.withLock {
            clears += 1
            if fails {
                throw URLError(.notConnectedToInternet)
            }
        }
    }
}

/// A scripted device-owner authenticator.
final class ScriptedAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Bool]
    private let available: Bool

    init(results: [Bool] = [], available: Bool = true) {
        self.results = results
        self.available = available
    }

    func canAuthenticate() -> Bool {
        available
    }

    func authenticate(reason _: String) async -> Bool {
        lock.withLock { results.isEmpty ? false : results.removeFirst() }
    }
}

// MARK: - Username (MSGR-4.9-IOS)

/// An in-memory `UsernameStoring` that records every save and can be told to fail.
final class InMemoryUsernameStore: UsernameStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Username?
    private var saves: [Username?] = []
    private var failing = false

    init(_ username: Username? = nil) {
        stored = username
    }

    var current: Username? {
        lock.withLock { stored }
    }

    var saved: [Username?] {
        lock.withLock { saves }
    }

    func failSaves() {
        lock.withLock { failing = true }
    }

    func loadUsername() throws -> Username? {
        lock.withLock { stored }
    }

    func saveUsername(_ username: Username?) throws {
        try lock.withLock {
            if failing {
                throw CocoaError(.fileWriteUnknown)
            }
            stored = username
            saves.append(username)
        }
    }
}

/// A `UsernamePasteboard` that records each copy.
final class RecordingPasteboard: UsernamePasteboard, @unchecked Sendable {
    struct Copy: Equatable {
        let link: String
        let expiresAfter: TimeInterval
        let localOnly: Bool
    }

    private let lock = NSLock()
    private var recorded: [Copy] = []

    var copies: [Copy] {
        lock.withLock { recorded }
    }

    func copy(_ link: String, expiresAfter: TimeInterval, localOnly: Bool) {
        lock.withLock { recorded.append(Copy(link: link, expiresAfter: expiresAfter, localOnly: localOnly)) }
    }
}

/// A `UsernameManaging` that answers as scripted and counts every call.
final class ScriptedUsernameManager: UsernameManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var reserveResults: [Result<UsernameReservation, UsernameFailure>]
    private var confirmResults: [Result<Username, UsernameFailure>]
    private var deleteResult: Result<Void, UsernameFailure>
    private var counts = (reserve: 0, confirm: 0, delete: 0, lookup: 0)

    init(
        reserve: [Result<UsernameReservation, UsernameFailure>] = [],
        confirm: [Result<Username, UsernameFailure>] = [],
        delete: Result<Void, UsernameFailure> = .success(())
    ) {
        reserveResults = reserve
        confirmResults = confirm
        deleteResult = delete
    }

    var reserveCalls: Int {
        lock.withLock { counts.reserve }
    }

    var confirmCalls: Int {
        lock.withLock { counts.confirm }
    }

    var deleteCalls: Int {
        lock.withLock { counts.delete }
    }

    var totalCalls: Int {
        lock.withLock { counts.reserve + counts.confirm + counts.delete + counts.lookup }
    }

    func reserve(_: Nickname) async throws(UsernameFailure) -> UsernameReservation {
        let next = lock.withLock {
            counts.reserve += 1
            return reserveResults.isEmpty ? .failure(.malformedResponse) : reserveResults.removeFirst()
        }
        return try next.get()
    }

    func confirm(_: UsernameReservation) async throws(UsernameFailure) -> Username {
        let next = lock.withLock {
            counts.confirm += 1
            return confirmResults.isEmpty ? .failure(.malformedResponse) : confirmResults.removeFirst()
        }
        return try next.get()
    }

    func delete() async throws(UsernameFailure) {
        let result = lock.withLock {
            counts.delete += 1
            return deleteResult
        }
        try result.get()
    }

    func lookup(_: Username) async throws(UsernameFailure) -> String? {
        lock.withLock { counts.lookup += 1 }
        return nil
    }
}

/// A `DiscoverabilitySetting` that records every `byNumber` it was asked to send and fails as scripted (MSGR-2.9-IOS).
final class RecordingDiscoverability: DiscoverabilitySetting, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [Bool] = []
    private var failures: Int

    init(failures: Int = 0) {
        self.failures = failures
    }

    var requests: [Bool] {
        lock.withLock { sent }
    }

    func set(byNumber: Bool) async throws {
        try lock.withLock {
            sent.append(byNumber)
            if failures > 0 {
                failures -= 1
                throw URLError(.notConnectedToInternet)
            }
        }
    }
}

/// `InMemoryPreferences` that also records which find-by-number values were marked synced.
final class SyncRecordingPreferences: PrivacyPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored = PrivacyPreferences.defaults
    private var marks: [FindByNumber] = []

    var current: PrivacyPreferences {
        lock.withLock { stored }
    }

    var synced: [FindByNumber] {
        lock.withLock { marks }
    }

    func load() throws -> PrivacyPreferences {
        lock.withLock { stored }
    }

    func save(_ preferences: PrivacyPreferences) throws {
        lock.withLock { stored = preferences }
    }

    func markDiscoverabilitySynced(_ value: FindByNumber) throws {
        lock.withLock { marks.append(value) }
    }
}

/// A `NotificationAuthorizing` that answers a scripted status and records every prompt (MSGR-2.9-IOS).
final class RecordingAuthorizer: NotificationAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var current: NotificationAuthorization
    private let grants: Bool
    private var prompts = 0
    private var reads = 0

    init(_ status: NotificationAuthorization, grants: Bool = true) {
        current = status
        self.grants = grants
    }

    var requestCount: Int {
        lock.withLock { prompts }
    }

    var statusReads: Int {
        lock.withLock { reads }
    }

    func set(_ status: NotificationAuthorization) {
        lock.withLock { current = status }
    }

    func status() async -> NotificationAuthorization {
        lock.withLock {
            reads += 1
            return current
        }
    }

    func requestAlertSound() async -> Bool {
        lock.withLock {
            prompts += 1
            if current == .notDetermined {
                current = grants ? .authorized : .denied
            }
            return current == .authorized
        }
    }
}

/// A `ProfileEditing` that keeps the profile in memory and answers each save as scripted.
final class RecordingProfileEditor: ProfileEditing, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: EditableProfile
    private var saves: [EditableProfile] = []
    private var outcomes: [Result<ProfileSaveResult, ProfileEditFailure>]

    init(_ profile: EditableProfile = .empty, outcomes: [Result<ProfileSaveResult, ProfileEditFailure>] = []) {
        stored = profile
        self.outcomes = outcomes
    }

    var saved: [EditableProfile] {
        lock.withLock { saves }
    }

    func load() async throws -> EditableProfile {
        lock.withLock { stored }
    }

    func save(_ profile: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
        let outcome: Result<ProfileSaveResult, ProfileEditFailure> = lock.withLock {
            saves.append(profile)
            stored = profile
            return outcomes.isEmpty ? .success(.uploaded) : outcomes.removeFirst()
        }
        return try outcome.get()
    }
}
