import Foundation
import MsgrAPI
import MsgrCore
import MsgrSettingsFeature
import MsgrStorage

/// MSGR-4.19-IOS: a username service with no network: `taken` has no free number, any other nickname reserves
/// `nickname.42`. With `gated`, each reserve waits for `release()` after signalling `waitForReserve()`.
final class ScriptedUsernameManager: UsernameManaging, @unchecked Sendable {
    static let unavailable = "taken"

    private let lock = NSLock()
    private let gated: Bool
    private var reserves: [String] = []
    private var confirms: [Username] = []
    private var arrived: CheckedContinuation<Void, Never>?
    private var hasArrived = false
    private var gate: CheckedContinuation<Void, Never>?
    private var isReleased = false

    init(gated: Bool = false) {
        self.gated = gated
    }

    var reserved: [String] {
        lock.withLock { reserves }
    }

    var confirmed: [Username] {
        lock.withLock { confirms }
    }

    /// Resolves once a reserve has arrived (its own signal, never a sleep).
    func waitForReserve() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in
                if hasArrived {
                    return true
                }
                arrived = continuation
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Lets the held reserve answer (whether it is already waiting or not yet).
    func release() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            isReleased = true
            return gate.take()
        }
        waiter?.resume()
    }

    func reserve(_ nickname: Nickname) async throws(UsernameFailure) -> UsernameReservation {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            reserves.append(nickname.value)
            hasArrived = true
            return arrived.take()
        }
        waiter?.resume()
        if gated {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let released = lock.withLock { () -> Bool in
                    if isReleased {
                        return true
                    }
                    gate = continuation
                    return false
                }
                if released {
                    continuation.resume()
                }
            }
        }
        guard nickname.value != Self.unavailable else { throw .noFreeDiscriminator }
        guard let username = Username("\(nickname.value).42") else { throw .malformedResponse }
        return UsernameReservation(username: username, reservationToken: "test")
    }

    func confirm(_ reservation: UsernameReservation) async throws(UsernameFailure) -> Username {
        lock.withLock { confirms.append(reservation.username) }
        return reservation.username
    }

    func delete() async throws(UsernameFailure) {}

    func lookup(_: Username) async throws(UsernameFailure) -> String? {
        nil
    }
}

/// A `UsernameStoring` that records every save; the first `failures` saves throw.
final class RecordingUsernameStore: UsernameStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var saves: [Username?] = []
    private var failuresLeft: Int

    init(failures: Int = 0) {
        failuresLeft = failures
    }

    var saved: [Username?] {
        lock.withLock { saves }
    }

    func loadUsername() throws -> Username? {
        lock.withLock { saves.last.flatMap(\.self) }
    }

    func saveUsername(_ username: Username?) throws {
        try lock.withLock {
            if failuresLeft > 0 {
                failuresLeft -= 1
                throw MsgrStorageError.writeFailed
            }
            saves.append(username)
        }
    }
}

/// A `ProfileEditing` that starts empty and records every save.
final class RecordingProfileEditor: ProfileEditing, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [EditableProfile] = []

    var saves: [EditableProfile] {
        lock.withLock { recorded }
    }

    func load() async throws -> EditableProfile {
        .empty
    }

    func save(_ profile: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
        lock.withLock { recorded.append(profile) }
        return .uploaded
    }
}
