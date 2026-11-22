/// Why the encrypted store could not be opened or read. Payload-free on purpose: no case ever carries a key, a record's
/// bytes, an address or an underlying error description, so an error can be shown or reported without leaking.
public enum MsgrStorageError: Error, Equatable, Sendable {
    /// The Keychain holds no `dbKey` but `msgr.sqlite` exists. Fatal: the database is unreadable without its key, and
    /// minting a new key would orphan it silently. Nothing was created, opened or written.
    case keyMissingForExistingDatabase
    /// A Keychain read or write failed (for example the device is locked). Never treated as "no key".
    case keychainUnavailable
    /// The system random generator failed while creating a new `dbKey`; no key was stored.
    case couldNotGenerateKey
    /// The stored `dbKey` is not exactly 32 bytes.
    case invalidKey
    /// SQLCipher could not open the file with the stored key (wrong key, not a database, I/O failure).
    case couldNotOpenDatabase
    /// A forward-only migration failed; the schema is left at the last fully applied migration.
    case couldNotMigrate
    /// On iOS, `msgr.sqlite` could not be given `FileProtectionType.completeUntilFirstUserAuthentication`. The database
    /// is not handed out, because an open file without its documented protection class would quietly weaken
    /// encryption at rest.
    case couldNotProtectFile
    /// The Keychain has no well-formed `identityKeyPair` or `registrationId` (the device is not registered).
    case identityMissing
    /// A stored row does not hold what its column promises (for example an unknown trust value).
    case corruptRecord
    /// Reserving prekey ids would pass `Int32.max`, the largest key id the server stores. Nothing was reserved; ids are
    /// never wrapped, because a wrapped id would reuse one already published.
    case preKeyIdSpaceExhausted
    /// A folder name that is blank after trimming whitespace. Nothing was written.
    case invalidFolderName
    /// A folder with that name (compared case-insensitively) already exists. Nothing was written.
    case folderNameTaken
    /// The string given as an aci is not a UUID. Nothing was written.
    case invalidAci
    /// A chat-list write (a folder, an assignment, a message, a conversation) failed in the database; the transaction
    /// was rolled back.
    case writeFailed
    /// No conversation has the given id (or it has no peer to send to). Nothing was written.
    case conversationNotFound
    /// No message has the given id. Nothing was written.
    case messageNotFound
    /// No identity key has been seen for the conversation's peer yet (no session was ever started), so there is no
    /// safety number to show. Nothing was written.
    case remoteIdentityMissing
    /// An edit this device may not make (MSGR-5.7-IOS): the message is not its own text, or the 24 h edit window has
    /// passed. Nothing was written.
    case editNotAllowed
    /// A reaction was not one bounded emoji grapheme.
    case invalidReaction
    /// Reading the chat list failed in the database (the observation stops; the caller may restart it).
    case readFailed
    /// MSGR-4.21-IOS: the App Group container (`group.com.jonathanecole.msgr`) could not be resolved — an unentitled or
    /// mis-signed build. Thrown LOUDLY instead of falling back to Application Support, where the Notification Service
    /// Extension could never read the store. Nothing was opened, moved or created.
    case sharedContainerUnavailable
    /// MSGR-4.21-IOS: `msgr.sqlite` does not exist and the caller may not create it (the Notification Service
    /// Extension: an empty database it made would hide the app's real one from its first-launch migration).
    case databaseMissing
    /// MSGR-4.21-IOS: a file of the one-time Application Support → App Group move could not be moved. The source is
    /// left in place, so the next launch re-runs the move; nothing is deleted before its copy is complete.
    case couldNotMigrateFiles
    /// MSGR-23.16-IOS: a custom story list whose name is blank after trimming or that names nobody. Nothing was
    /// written.
    case invalidStoryList
}
