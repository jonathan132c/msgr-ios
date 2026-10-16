#if DEBUG && canImport(UIKit)
    import Foundation
    import MsgrSecurity
    import UIKit

    /// A complete existing account whose secure reads fail until a real background/foreground transition.
    /// No real Keychain, account or network is touched; this entire seam is absent from Release.
    final class UITestLockedKeychain: KeychainStoring, @unchecked Sendable {
        private let backing: InMemoryKeychain
        private let lock = NSLock()
        private var available = false
        private var didBackground = false
        private var observers: [NSObjectProtocol] = []

        init(backing: InMemoryKeychain) {
            self.backing = backing
            observers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
            ) { [weak self] _ in
                self?.markBackground()
            })
            observers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
            ) { [weak self] _ in
                self?.makeAvailable()
            })
        }

        deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        private func markBackground() {
            lock.withLock { didBackground = true }
        }

        private func makeAvailable() {
            lock.withLock {
                if didBackground {
                    available = true
                }
            }
        }

        func get(account: String) throws(KeychainError) -> Data? {
            guard lock.withLock({ available }) else { throw .unexpectedStatus(-25308) }
            return try backing.get(account: account)
        }

        func set(_ data: Data, account: String) throws(KeychainError) {
            try backing.set(data, account: account)
        }

        func delete(account: String) throws(KeychainError) {
            try backing.delete(account: account)
        }
    }
#endif
