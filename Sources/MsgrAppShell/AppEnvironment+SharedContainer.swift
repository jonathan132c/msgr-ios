import Foundation
import MsgrStorage

/// MSGR-4.21-IOS: the composition root's App Group parts. The encrypted store lives in the container the app shares
/// with its Notification Service Extension (a second process with its own connection, in WAL mode); live delivery
/// processes each envelope under the same `CrossProcessLock` the extension takes (`deliveryLock`), and an older
/// install's files are moved into the container inside the launch open, before anything reads them.
extension AppEnvironment {
    /// Moves an older install's `msgr.sqlite` (+ sidecars) and `attachments/` from Application Support into the App
    /// Group container `root` (`SharedContainerMigrator`: move-if-absent, destination wins, safe to re-run).
    static func migrateLegacyStore(into root: URL) throws(MsgrStorageError) {
        guard let legacy = SharedContainerMigrator.applicationSupport() else { return }
        try SharedContainerMigrator(legacyRoot: legacy, sharedRoot: root).migrate()
    }

    /// The cross-process lock the app's delivery shares with the extension; nil without the App Group container, and
    /// off iOS (there is no extension on macOS, where `swift test` runs).
    static func makeDeliveryLock() -> CrossProcessLock? {
        #if os(iOS)
            guard let root = try? SharedContainer.url() else { return nil }
            return CrossProcessLock(url: SharedContainer.deliveryLockURL(in: root))
        #else
            return nil
        #endif
    }
}
