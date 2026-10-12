import Foundation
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
