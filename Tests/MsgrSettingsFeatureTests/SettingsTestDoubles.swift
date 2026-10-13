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

    init(_ preferences: PrivacyPreferences = .defaults) {
        stored = preferences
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
        lock.withLock { stored }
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
