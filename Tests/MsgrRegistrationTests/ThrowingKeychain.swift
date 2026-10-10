import Foundation
import MsgrSecurity

/// An `InMemoryKeychain` whose `failingSet`-th `set` call (1-based) throws, simulating a Keychain write that fails
/// after `POST /registration` returned 200. Deletes and reads always reach the backing store, so a test can assert
/// exactly what was left behind.
final class ThrowingKeychain: KeychainStoring, @unchecked Sendable {
    let backing: InMemoryKeychain
    private let failingSet: Int
    private let lock = NSLock()
    private var sets = 0

    init(failingSet: Int, backing: InMemoryKeychain = InMemoryKeychain()) {
        self.failingSet = failingSet
        self.backing = backing
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        let call = lock.withLock {
            sets += 1
            return sets
        }
        if call == failingSet {
            throw .unexpectedStatus(-25300)
        }
        try backing.set(data, account: account)
    }

    func get(account: String) throws(KeychainError) -> Data? {
        try backing.get(account: account)
    }

    func delete(account: String) throws(KeychainError) {
        try backing.delete(account: account)
    }
}

/// A clock a test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }

    /// `now` in the wire's millisecond epoch, offset by `seconds`.
    func epochMillis(after seconds: TimeInterval = 0) -> Int64 {
        Int64((now.timeIntervalSince1970 + seconds) * 1000)
    }
}
