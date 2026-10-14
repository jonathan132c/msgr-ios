#if DEBUG
    import MsgrCore

    /// DEBUG builds only: the Privacy artboard's values (design/msgr/Privacy.dc.html) for previews and UI-test
    /// launches. The artboard's username, device count and switch states live ONLY here; a shipped build shows the
    /// account's real values.
    public enum PrivacySettingsFixture {
        /// rowan.42, 2 of 5 linked devices, backups off.
        public static let account = AccountSummary(
            username: "rowan.42",
            linkedDevices: LinkedDeviceCount(linked: 2, limit: 5),
            backupsOn: false
        )

        /// Read receipts, typing indicators, App lock and Block screenshots on; relay off; number hidden; PIN on; new
        /// chats disappear after 1 week.
        public static let preferences = PrivacyPreferences(
            readReceipts: true,
            typingIndicators: true,
            numberVisibility: .nobody,
            appLock: true,
            blockScreenshots: true,
            alwaysRelayCalls: false,
            registrationLockOn: true,
            defaultTimerSeconds: 604_800
        )
    }
#endif
