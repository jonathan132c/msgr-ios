import MsgrCore

/// One cell of the recovery-key grid: the group's text and whether it is drawn in the accent color.
public struct RecoveryKeyGroupCell: Identifiable, Equatable, Sendable {
    public let index: Int
    public let text: String
    /// The artboard's checkerboard: (row + index) odd draws `accent`, even draws `text`.
    public let isAccent: Bool

    public var id: Int {
        index
    }

    /// `recovery-key-group-<index>`.
    public var accessibilityIdentifier: String {
        "recovery-key-group-\(index)"
    }
}

/// One tier card of step 2: eyebrow (`Free` / `US$1.99 a month`), title and detail, as the artboard draws them.
public struct BackupTierCard: Identifiable, Equatable, Sendable {
    public let tier: BackupTier
    public let eyebrow: String
    public let title: String
    public let detail: String

    public var id: String {
        tier.rawValue
    }

    /// `backup-setup-tier-<tier>`.
    public var accessibilityIdentifier: String {
        "backup-setup-tier-\(tier.rawValue)"
    }
}

/// Every string secure-backup setup shows (MSGR-9.3-IOS; step 2 is design/msgr/Backups.dc.html word for word), and the
/// recovery-key grid's cells. Pure, so the copy and the grid are pinned by `swift test` without a simulator.
public enum BackupSetupPresenter {
    // MARK: Header

    /// `Secure backups · step N of 3`.
    public static func stepLabel(_ step: BackupSetupModel.Step) -> String {
        "Secure backups · step \(stepNumber(step)) of 3"
    }

    public static func title(_ step: BackupSetupModel.Step) -> String {
        switch step {
        case .explain: "Back up your chats"
        case .saveKey: "Save your recovery key"
        case .confirm: "Confirm your recovery key"
        case .done: "Backups are ready"
        }
    }

    public static let backLabel = "Back to privacy"

    // MARK: Step 1

    public static let explainBody =
        "A secure backup keeps your chats if you lose or replace this phone. It is locked with a recovery key that "
            + "only you hold, so msgr can never read it."
    public static let explainPoints = [
        "Your phone makes a 64-character recovery key.",
        "You save it somewhere safe: a password manager or on paper.",
        "You type part of it back to show it is saved.",
    ]
    public static let continueLabel = "Continue"

    // MARK: Step 2 (the artboard)

    public static let keyExplanation =
        "This key was made on your phone and is the only way to open your backup. We never receive it and cannot "
            + "reset it."
    public static let exampleKeyLabel = "Example key · 64 characters"
    public static let copyLabel = "Copy recovery key"
    public static let passwordManagerLabel = "Password manager"
    public static let printLabel = "Print or write down"
    public static let acknowledgment =
        "I understand that if I lose this key, my backup is gone for good and nobody can recover it."
    public static let turnOnLabel = "Turn on backups"
    public static let footnote = "Daily over Wi-Fi. Turning backups off deletes the stored copy."

    public static let tierCards = [
        BackupTierCard(tier: .free, eyebrow: "Free", title: "All text", detail: "Plus your last 45 days of media"),
        BackupTierCard(
            tier: .paid,
            eyebrow: "US$1.99 a month",
            title: "All media",
            detail: "Full history, up to 100 GB"
        ),
    ]

    /// The 16 groups of `key`, row by row, with the artboard's alternating text / accent coloring.
    public static func cells(_ key: RecoveryKey) -> [RecoveryKeyGroupCell] {
        key.groups.enumerated().map { index, text in
            RecoveryKeyGroupCell(index: index, text: text, isAccent: isAccentGroup(index))
        }
    }

    /// Whether group `index` is drawn in `accent`: the artboard's `(floor(i / 4) + i) % 2 == 1`, a checkerboard over
    /// the 4-column grid.
    public static func isAccentGroup(_ index: Int) -> Bool {
        (index / 4 + index) % 2 == 1
    }

    /// What Print or write down prints: the heading, the grouped key four groups to a line, and the warning.
    public static func printText(_ key: RecoveryKey) -> String {
        let lines = stride(from: 0, to: key.groups.count, by: 4).map {
            key.groups[$0 ..< $0 + 4].joined(separator: " ")
        }
        return (["msgr recovery key", ""] + lines + ["", acknowledgment]).joined(separator: "\n")
    }

    // MARK: Step 3

    public static let confirmBody = "Type these four groups of your recovery key to show it is saved."

    /// `Group N` (1-based) for the field asking for group `index`.
    public static func groupFieldLabel(_ index: Int) -> String {
        "Group \(index + 1)"
    }

    public static let confirmLabel = "Confirm and turn on"

    // MARK: Done

    public static let doneBody =
        "Your recovery key is confirmed and this phone is set up. Your first backup hasn't run yet; until it does, "
            + "Privacy shows Pending first backup."
    /// Existing uploaded backups must not be described as waiting for their first upload.
    public static func doneBody(for state: BackupState) -> String {
        state == .on ? "Secure backups are on. Keep the recovery key you already saved; it cannot be shown again." :
            doneBody
    }

    public static let doneLabel = "Done"
    public static let applyTierLabel = "Apply backup tier"

    public static func activeTierLabel(_ tier: BackupTier) -> String {
        tier == .paid ? "Current tier: All media" : "Current tier: Free"
    }

    // MARK: Back up now (MSGR-9.4-IOS)

    public static let backUpNowLabel = "Back up now"
    public static let backingUpLabel = "Backing up…"
    public static let lastBackupLabel = "Last backup"
    public static let neverBackedUp = "Never"

    public static func mediaProgress(_ progress: BackupMediaProgress) -> String {
        "Media saved: \(progress.completed) of \(progress.required)"
    }

    /// The Last backup row's value: the formatted time, or "Never" before the first backup.
    public static func lastBackupValue(_ formatted: String?) -> String {
        formatted ?? neverBackedUp
    }

    /// What a failed Back up now says. Static per case: never a server answer.
    public static func backUpNowFailure(_ error: BackupNowError) -> String {
        switch error {
        case .paidTierNotActive:
            "The paid tier isn't active yet, so nothing was backed up. Free backups were not used instead."
        case .tooLarge:
            "Your backup is larger than the free tier allows"
        case .notConfigured:
            "Secure backups aren't set up on this phone."
        case .failed:
            "Backup failed. Check your connection and try again."
        }
    }

    private static func stepNumber(_ step: BackupSetupModel.Step) -> Int {
        switch step {
        case .explain: 1
        case .saveKey: 2
        case .confirm, .done: 3
        }
    }
}
