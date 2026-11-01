import GRDB

extension MsgrMigrations {
    /// `v16_contact_names` (MSGR-2.12-IOS): `peer_profiles.contact_name`, the nonblank name this device's address book
    /// gives a contact the user CHOSE in Find contacts — the third fallback of `DisplayNameRule` (after the decrypted
    /// profile name and the username), so a peer added from contacts is never "Unknown" while their contact name is
    /// known, and keeps it across relaunches and nameless profile fetches. Only the chosen contact's name is written,
    /// only inside this SQLCipher-encrypted database; it never leaves the device (`discovered_contacts` still holds
    /// only hashes and acis). Nullable and additive: existing rows read NULL, nothing is rebuilt and no title changes.
    /// Appended AFTER every shipped migration (forward-only).
    static func registerContactNames(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v16_contact_names") { db in
            try db.execute(sql: "ALTER TABLE peer_profiles ADD COLUMN contact_name TEXT")
        }
    }
}
