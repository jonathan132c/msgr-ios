import Foundation

/// MSGR-4.21-IOS: the App Group container the app and its Notification Service Extension share. The encrypted
/// database, the attachment store and the cross-process delivery lock live here (not in Application Support, which the
/// extension cannot see).
///
/// Invariant: `url()` never falls back to another directory. An unentitled or mis-signed build has no container, and
/// a silent fallback would split the store between two places; it throws `.sharedContainerUnavailable` instead.
public enum SharedContainer {
    /// The App Group both targets carry in `com.apple.security.application-groups` (registered on team C7NXKNYHK8).
    public static let appGroupIdentifier = "group.com.jonathanecole.msgr"

    /// The attachment store's directory name under the container.
    public static let attachmentsDirectoryName = "attachments"

    /// The cross-process delivery lock's file name under the container (`CrossProcessLock`).
    public static let deliveryLockName = "msgr.delivery.lock"

    /// The container's root, or `.sharedContainerUnavailable` when the process has no App Group entitlement.
    public static func url(
        resolve: (String) -> URL? = { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    ) throws(MsgrStorageError) -> URL {
        guard let root = resolve(appGroupIdentifier) else { throw .sharedContainerUnavailable }
        return root
    }

    /// `msgr.sqlite` under `root`.
    public static func databaseURL(in root: URL) -> URL {
        root.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false)
    }

    /// The attachment store's directory under `root`.
    public static func attachmentsURL(in root: URL) -> URL {
        root.appendingPathComponent(attachmentsDirectoryName, isDirectory: true)
    }

    /// The delivery lock file under `root`.
    public static func deliveryLockURL(in root: URL) -> URL {
        root.appendingPathComponent(deliveryLockName, isDirectory: false)
    }
}
