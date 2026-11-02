import GRDB

extension MsgrMigrations {
    /// `v17_onboarding` (MSGR-4.19-IOS): `preferences.onboarding_complete`, set once the post-registration onboarding
    /// (username, then the skippable profile and find-contacts steps) has finished, so every later launch goes straight
    /// to the tabs. It is written only by `PreferencesStore.writeOnboardingComplete`, so a Privacy `write` or a
    /// `writeUsername` never touches it. Additive: an upgraded row reads 0 (an account that already has a username is
    /// still routed past onboarding by its username). Appended AFTER every shipped migration (forward-only).
    static func registerOnboarding(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v17_onboarding") { db in
            try db.execute(sql: "ALTER TABLE preferences ADD COLUMN onboarding_complete INTEGER NOT NULL DEFAULT 0")
        }
    }
}
