import MsgrCore
import MsgrProtocol

/// Every string the registration Restore from backup step shows (MSGR-9.6-IOS). Static per case: nothing here ever
/// interpolates a key, a group's text, a URL or a server body.
enum RegistrationRestorePresenter {
    /// The header's eyebrow, as the backup setup artboard's "Secure backups · step 2 of 3".
    static let eyebrow = "Secure backups · restore"

    static func title(_ phase: RegistrationRestorePhase) -> String {
        switch phase {
        case .offer: "Restore from backup"
        case .entering: "Enter your recovery key"
        case .restoring: "Restoring your chats"
        case .restored: "Your chats are back"
        }
    }

    /// `restoresMedia`: whether a media pass follows the restore — only then does the restored body promise downloads.
    static func body(_ phase: RegistrationRestorePhase, restoresMedia: Bool) -> String {
        switch phase {
        case .offer:
            "If you turned on secure backups on another phone, your 64-character recovery key brings your chats back "
                + "here. Skip to start with no history."
        case .entering:
            "Type the 64 characters of your recovery key. Capitals and spaces don't matter."
        case .restoring:
            "Downloading and checking your backup. Nothing is added until all of it checks out."
        case .restored where restoresMedia:
            "Your conversations and messages are on this phone. Photos and files download next."
        case .restored:
            "Your conversations and messages are on this phone."
        }
    }

    /// The key card's label (the artboard's "Example key · 64 characters").
    static let keyCardLabel = "Recovery key · 64 characters"
    static let restoreFromBackupLabel = "Restore from backup"
    static let skipLabel = "Skip"
    static let restoreLabel = "Restore"
    static let cancelLabel = "Cancel"
    static let continueLabel = "Continue"
    static let footnote = "Sessions and keys are never restored: this phone makes new ones."

    /// A group field's VoiceOver label.
    static func groupLabel(_ index: Int) -> String {
        "Group \(index + 1) of \(RecoveryKey.groupCount)"
    }

    /// What a failed restore says. A wrong key — whether the server holds no backup for it or the archive's first chunk
    /// does not open — says exactly "That key doesn't open a backup".
    static func message(_ failure: BackupRestoreFailure) -> String {
        switch failure {
        case .wrongKey, .noBackupForKey: wrongKey
        case .noArchive: "This backup has nothing to restore yet."
        case .downloadFailed: "Couldn't download your backup. Check your connection and try again."
        case .corrupted, .invalidArchive: "Your backup is damaged and can't be restored. Nothing was added."
        case .storeUnavailable: "Couldn't save your chats on this phone. Try again."
        case .busy: "Another backup task is running. Try again in a moment."
        case .cancelled: "Restore stopped. Nothing was added."
        }
    }

    static let wrongKey = "That key doesn't open a backup"
}
