# Notification Service Extension — storage, keys and the security tradeoff (MSGR-4.21-IOS)

## What changed

| | Before | Now |
|---|---|---|
| Keychain accessibility (dbKey, identityKeyPair, registrationId, deviceCredential) | `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` |
| Keychain access group (the same four items) | the app's default (its application identifier) | `C7NXXNYHK8.com.jonathanecole.msgr.shared`, shared by app + extension |
| Secure-backup items (backupId, backupAuthKey, backupArchiveKey, backupEnrollmentPending) | WhenUnlockedThisDeviceOnly, app's default group | unchanged: WhenUnlockedThisDeviceOnly, app's default group, never migrated, unreadable by the extension |
| Database, attachments | Application Support | App Group `group.com.jonathanecole.msgr` container |
| SQLite journal | rollback journal, one process | WAL + `busy_timeout`, two processes |

Unchanged: every item stays `ThisDeviceOnly` and non-synchronizable (never in a backup, never in iCloud Keychain,
never on another device); the database stays SQLCipher-encrypted under the Keychain `dbKey` with
`cipher_memory_security` on and `completeUntilFirstUserAuthentication` file protection (now also on the `-wal` /
`-shm` sidecars); attachments stay sealed per file with `.complete` protection; the key is still never re-created over
an existing file.

## Why AfterFirstUnlock

The extension runs when a push arrives, which is usually while the phone is locked. A `WhenUnlocked` item cannot be read
then, so the extension could never decrypt and every notification would stay generic. `AfterFirstUnlockThisDeviceOnly`
is the class Signal uses for the same reason.

**The tradeoff.** After the first unlock since boot, the database key and the identity / session material are readable
by msgr's processes while the phone is locked, where before they were readable only while unlocked. An attacker who
takes a phone that has been unlocked once since boot and keeps it powered can, with a code-execution exploit in a msgr
process, read those keys while the screen is locked. A phone powered off or rebooted and not yet unlocked keeps them
unreadable, as before; the keys still never leave the device or reach a backup. The database file was already readable
in that state (`completeUntilFirstUserAuthentication`), so the change widens the key's window to match the file's.

The change is scoped to what the extension needs (`KeychainItem.isSharedWithExtension`). The secure-backup auth and
archive keys (MSGR-9.3-IOS) and the backup id are NOT lowered: they stay `WhenUnlockedThisDeviceOnly` in the app's own
keychain group, the migration never touches them, and the extension's entitlement does not name that group, so neither
a locked phone nor the extension process can read them.

Mitigations kept: the preview is shown only while "Show message text" is on AND App lock is off (an extension has no
lock controller, so an enabled App lock always counts as locked); the notification's metadata is the random local
message id only; nothing in the extension logs; the extension links no UI code.

**App lock hides the text, not the sender.** The rewritten notification's title is always the conversation title (the
ticket's title rule, and the same title the app's own local banners have carried since MSGR-4.7-IOS), so with App lock
on an alert push now shows WHO is messaging on the lock screen where before only the relay's sender-free generic alert
showed. App lock gates only the body. This was decided deliberately: a user who must hide senders too turns
notifications off for msgr (or hides previews in iOS Settings), as with Signal's own name-only setting; a per-app
"hide sender" option is a separate ticket.

## Keychain access group

The app carries `keychain-access-groups = [$(AppIdentifierPrefix)com.jonathanecole.msgr,
$(AppIdentifierPrefix)com.jonathanecole.msgr.shared]` — its own group FIRST, so it stays the app's default group — and
the extension carries only `$(AppIdentifierPrefix)com.jonathanecole.msgr.shared`.
`MsgrKeychain(accessGroup: MsgrKeychain.sharedAccessGroup)` names the shared group on every add of a shared item and on
the migration's update; an app-only item names no group, so it lands in the app's default group. Lookups name no group,
so they find an item in any group the process may read. An upgraded install's shared items sit in the app's own group
until the app's first launch of this build moves them; a push before that shows the generic alert (as a `WhenUnlocked`
item on a locked phone did anyway).

## Upgrade migration

At every app launch, until done:

- `KeychainAccessibilityMigration` moves each SHARED `KeychainItem` (identityKeyPair, registrationId, dbKey, then
  deviceCredential) to the new class and the shared group **in place** with `SecItemUpdate` — never delete-then-add, so
  a crash cannot lose an identity key. An item still unreadable (a locked launch) is retried at the next launch; an item
  already current is untouched; the secure-backup items are never touched. deviceCredential, the commit marker, moves
  LAST and only once every other shared item has (a deferred key defers it too): the extension sees only the shared
  group, and a credential there without its keys would read as corrupt and be deleted.
- `SharedContainerMigrator` moves `msgr.sqlite` (+ `-journal`, `-wal`, `-shm`) and `attachments/` from Application
  Support into the container: rename when absent (atomic on one volume; across volumes copy to a `.migrating` name, then
  rename, then delete the source), destination wins when both exist, directories merged entry by entry, a half-written
  staging copy discarded and redone. A second run moves nothing. It runs inside the database open, before anything reads.
  MSGR-11.86-IOS: the cold-launch plaintext purge runs when the attachment store is built, BEFORE this move, so the
  launch open (`AppEnvironment.openSharedStore`) purges the store's decrypted-temp `tmp/` again right after the move —
  a dead older process's plaintext under Application Support's `attachments/tmp` never survives into the container
  past the launch that moved it. Nothing can be using a temp file then (none is exported before the database is open),
  and sealed files are never touched by either purge.
- No App Group container (an unentitled or mis-signed build) is `MsgrStorageError.sharedContainerUnavailable` — the
  database does not open — never a silent fallback to Application Support.

Until an upgraded phone opens the new build once, the extension finds no database in the container and shows the
generic alert; it never creates one (an empty database there would hide the real one from the migration).

## Two processes, one database

- WAL mode lets the app read while the extension writes and vice versa; `busy_timeout` (5 s) makes a write wait for the
  other process's transaction instead of failing.
- `CrossProcessLock` (`flock` on `msgr.delivery.lock` in the container) is held while ONE envelope is processed — the
  duplicate check, the decrypt and the commit — by whichever process has it; the other then sees the guid as a duplicate.
  It is released as soon as the transaction commits (`EnvelopeProcessor.process(_:committed:)`): the delivery receipt's
  network send runs outside it, so a slow network never makes the other process time out (pinned by
  `ExtensionDeliveryLockTests`).
  The extension waits at most 3 s, then shows the original alert; the app waits at most 5 s, then leaves the envelope
  queued (never acked).
- GRDB observes only its own connection's writes: the app re-fetches every live observation on foreground
  (`MsgrDatabase.notifyExternalChanges`).
- `extension_notified` (v18) holds the local id of each message the extension announced, so the app posts no second
  banner for it. MSGR-11.86-IOS: the app's launch open prunes every marker whose message is no longer in `messages`
  (`MessageStore.pruneExtensionNotified`, one `DELETE`, after the expiry purge), so the table never outgrows the
  messages it describes. Markers for stored messages remain: the extension marks only after the message's transaction
  committed, and the prune sees committed rows in one write transaction, including another process's writes.
- The rewrite's title follows the app's own rule (MSGR-11.86-IOS): the conversation title trimmed of surrounding
  whitespace, "Unknown" when absent or blank (`NotificationPayload.title(from:)`, pinned equal to
  `ConversationPresenter.name` by `NotificationTitleParityTests`); the thread identifier is the same string.
- MSGR-24.1-IOS: both database opening paths observe GRDB's process-wide suspension notifications. Scene backgrounding
  holds one background task through the ten-second socket grace. Once socket.stop completes, or on task expiry,
  storage is suspended before the final task ends. Foreground entry resumes before launch retries or services access
  storage. Push wakes use the same lifecycle owner, resume before cold resolution, and suspend when the final
  background lease ends; overlapping wakes and scene grace retain protection until the last one finishes.
  Registration completed in the background defers service installation until the scene is active, preserving any
  outstanding background protection. A later CallKit answer, decline, end or reset takes its own lease and resumes
  before accessing Signal stores, even after the VoIP pull suspended them; expiry cancels the action's work.
  A suspended write throws and rolls back; delivery releases its CrossProcessLock and never acknowledges that storage
  failure. The next resumed drain decrypts the redelivered ciphertext and stores it once.
- Extension expiry reserves the original alert's one completion, stops the drain, suspends storage, then delivers
  the original unchanged. It does not wait for an outstanding network response; a late drain cannot rewrite or silence
  that alert. A reused extension process resumes before opening the existing database for its next request. Neither
  process logs this path. The physical-device crash-report check is in docs/manual-tests.md (MSGR-24.1-IOS).

## One push, two drains, one notification (MSGR-4.24-IOS)

The relay's alert push carries `mutable-content` AND `content-available`, so iOS starts this extension AND wakes a
running app for the same push, and both drain the same mailbox under the lock above. Exactly one of them stores each
envelope, so the extension's run answers one of THREE outcomes (`ExtensionOutcome`) instead of an optional:

| Outcome | When | What the push shows |
|---|---|---|
| `rewrite` | the extension stored a text | the rewrite (title, gated text, route) |
| `nothingNew` | the drain ran to its end (`DrainResult.completed`) and stored no text and nothing unannounced — the app stored the push's envelopes first (duplicates here, or already gone), or the push carried only receipts / typing | nothing: an empty `UNMutableNotificationContent` (no alert, sound or `userInfo`); the app's banner is the message's one notification, and the wake's first banner plays the push's one sound |
| `failed` | no container / registration / key / database, the lock held past the wait, a network or storage error, a run stopped by expiry, a drain cut short or one that left a call / sync envelope for the app, or one that stored something no text announces (`DrainResult.storedUnannounced`: an Undecryptable or Unsupported row, a reaction, poison, a blocked sender's envelope) | the ORIGINAL generic alert, so no message is ever left without a notification |

`serviceExtensionTimeWillExpire` still hands back the original. Which stored outcomes are announce-free is one
exhaustive switch with no `default` (`DeliveryCoordinator.isUnannounced`): only a duplicate, a receipt and a typing
indicator. When the APP stores an envelope first, the extension sees a duplicate (or an emptied mailbox) and is silent,
so the app announces every message ROW it stores while in the background: a text or attachment as before, and an
Undecryptable / Unsupported / Dropped content row as "New message" (`DeliveryCoordinator` hands its id to `onNewText`;
pinned by `SingleNotificationRaceTests`). Envelopes that add no row — a reaction, edit or pin, poison, a blocked
sender's envelope — get the original alert only when the extension stores them itself; stored first by the app they add
no notification, as no message row arrived.

During an app push wake, rows sharing a final display title get one banner (MSGR-11.97-IOS), even across conversations.
After a title has notified, a later titled row stops after its title lookup (no extension-notified read, no preview
preparation); an untitled row still checks extension-notified state and resolves its final title, but skips preview
preparation. Every envelope still commits and is acknowledged; the callback stays awaited after the coordinator's FIFO
gate and cross-process lock are released. The first admitted banner sounds and later distinct titles are silent for an
alert wake. See [push-alerts.md](push-alerts.md) for the app's coalescing and preview-work boundary.

**Notification Filtering entitlement (UNVERIFIED on a device).** Apple documents that a service extension silences a
remote notification by handing back empty content only when it holds the
`com.apple.developer.usernotifications.filtering` entitlement, which Apple grants on request to the team. The
`NotificationService` target does not declare it yet (project.yml lists only the App Group and keychain group): adding it
before Apple granted it to this team makes the automatic provisioning profile, and so every signed build, fail. Without
it a device may still show the relay's original alert (or an empty banner) for a `nothingNew` push — the duplicate this
ticket removes. The MSGR-4.24-IOS two-phone step in docs/manual-tests.md must check this; once Apple grants the
entitlement, add it under the target's `entitlements.properties` in project.yml.

## Notification sound (MSGR-20.7-IOS)

A rewritten alert names the supplied sound: `MessageNotificationSound.sound`, i.e.
`UNNotificationSound(named: UNNotificationSoundName("notification.wav"))`, the same sound the app's own sounding
banners (`LocalMessageNotifier`) carry. iOS resolves a notification sound name against the MAIN app bundle (also for
an alert an extension rewrites), so the file is committed under `App/Sounds/` and bundled at `Msgr.app`'s root — never
in the extension target (`BundledSoundTests` checks the built bundle; provenance in docs/third-party.md). Only the
rewrite sets it: a failure or expiry still hands back the ORIGINAL alert with the relay's own sound, and `nothingNew`
still hands back an empty content with no sound (pinned by `NotificationServiceSoundTests`). Whether the named sound
plays audibly for an extension-rewritten alert on a locked phone is a device observation (docs/manual-tests.md).

## Memory budget

iOS gives a notification service extension about 24 MB. The extension links no MsgrAppShell (no SwiftUI screens, no
WebRTC), opens no socket, builds no call coordinator and downloads no attachment; if iOS still kills it, the original
generic alert shows. Its real headroom is only measurable on a device (the MSGR-4.21-IOS manual test).

## Human steps signing cannot do

Both App IDs (`com.jonathanecole.msgr`, `com.jonathanecole.msgr.NotificationService`) and the App Group are registered
on team C7NXXNYHK8 with App Groups enabled (2026-11-03); the TestFlight archive's automatic signing
(`-allowProvisioningUpdates`) mints the extension's profile. If the archive reports a missing capability for
`keychain-access-groups` or the App Group on either App ID, enabling it in the Apple Developer portal is a human step.

`make gate` (its own `make archive-check` leg — never the cheap `gate-checks` slot) runs the TestFlight workflow's archive itself — the same `xcodebuild archive` of the Msgr scheme,
Release, `generic/platform=iOS`, with signing off because the gate holds no App Store Connect key, into its own
`.build/ArchiveDerivedData` — and then the workflow's own `scripts/check_extension_embedded.sh` on the archived
`Products/Applications/Msgr.app`. Without xcodegen or xcodebuild the leg is skipped, never failed. Signing never changes what an archive embeds.

The lane's gate plan does NOT run the archive: per PR it checks only the simulator product its UI tests just built
(`make extension-check`). The Release archive and its embedding check run every night in testflight.yml's own
`archive-check` job (`make archive-run`, which fails rather than skips without the tools), independent of the
regression gate; the signed `upload` job repeats the check and mints the profile above.
