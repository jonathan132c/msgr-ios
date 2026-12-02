import Foundation
import MsgrProtocol
import MsgrSecurity
import MsgrStorage

/// What the share extension runs against (MSGR-28.4-IOS). Production is the App Group container the app keeps its
/// encrypted store in and `MsgrKeychain` in the SHARED access group only — the extension's entitlement names no other,
/// so the app-only items (the secure-backup keys) stay out of its reach. Tests inject a temporary container and an
/// in-memory Keychain through the same `open()`.
public struct ShareExtensionEnvironment: Sendable {
    /// The App Group container root (`.sharedContainerUnavailable` without the entitlement).
    public var containerRoot: @Sendable () throws(MsgrStorageError) -> URL
    /// The Keychain holding `dbKey` (the shared access group).
    public var keychain: any KeychainStoring
    /// The attachment store's file-protection step (`EncryptedAttachmentStore.systemProtection` in production).
    public var applyProtection: EncryptedAttachmentStore.ApplyProtection

    public init(
        containerRoot: @escaping @Sendable () throws(MsgrStorageError) -> URL,
        keychain: any KeychainStoring,
        applyProtection: @escaping EncryptedAttachmentStore.ApplyProtection = EncryptedAttachmentStore.systemProtection
    ) {
        self.containerRoot = containerRoot
        self.keychain = keychain
        self.applyProtection = applyProtection
    }

    /// The real extension: the App Group container and the shared-access-group Keychain.
    public static func production() -> ShareExtensionEnvironment {
        ShareExtensionEnvironment(
            containerRoot: { () throws(MsgrStorageError) in try SharedContainer.url() },
            keychain: MsgrKeychain(accessGroup: MsgrKeychain.sharedAccessGroup)
        )
    }

    /// Opens the app's EXISTING encrypted store (never creating one — `.databaseMissing` before the app's first run)
    /// and the attachment store beside it, and returns the picker's conversation source, the stored preferences (App
    /// lock, Block screenshots) and the one outbox.
    public func open() throws(MsgrStorageError) -> ShareExtensionParts {
        let root = try containerRoot()
        let database = try MsgrDatabase.openExisting(at: SharedContainer.databaseURL(in: root), keychain: keychain)
        let attachments = EncryptedAttachmentStore(
            root: SharedContainer.attachmentsURL(in: root), applyProtection: applyProtection
        )
        return ShareExtensionParts(
            conversations: ConversationStore(database: database),
            preferences: PreferencesStore(database: database),
            outbox: ShareOutbox(shares: PendingShareStore(database: database), attachmentStore: attachments)
        )
    }
}

/// The opened stores the share extension uses: the conversation list it offers, the preferences it obeys (read, never
/// written) and the ONE outbox it writes through.
public struct ShareExtensionParts: Sendable {
    public let conversations: ConversationStore
    public let preferences: PreferencesStore
    public let outbox: ShareOutbox
}

/// Opens the environment's store at most once, on whichever thread first asks (MSGR-28.4-IOS). The open reads the
/// Keychain, keys SQLCipher and runs the migrator, and can wait on the app's or the Notification Service Extension's
/// lock for the busy timeout, so the principal class never calls it on the main thread: the picker's detached load
/// asks first, and the main thread only reads the settled result (`opened`) afterwards.
public final class ShareStoreOpener: @unchecked Sendable {
    private let open: @Sendable () throws -> ShareExtensionParts
    private let lock = NSLock()
    private var result: Result<ShareExtensionParts, any Error>?

    public init(_ environment: ShareExtensionEnvironment) {
        open = { try environment.open() }
    }

    init(open: @escaping @Sendable () throws -> ShareExtensionParts) {
        self.open = open
    }

    /// The opened parts, opening the store on the first call (blocking the caller); a failed open is remembered and
    /// rethrown, never retried.
    public func parts() throws -> ShareExtensionParts {
        try lock.withLock {
            if let result {
                return try result.get()
            }
            let opened = Result { try open() }
            result = opened
            return try opened.get()
        }
    }

    /// The parts when an earlier `parts()` call opened them; nil before that or after a failed open. Never opens.
    public var opened: ShareExtensionParts? {
        lock.withLock { try? result?.get() }
    }
}
