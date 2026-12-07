# Notification Service Extension — storage, keys and the security tradeoff (MSGR-4.21-IOS)

## What changed

| | Before | Now |
|---|---|---|
| Keychain accessibility (dbKey, identityKeyPair, registrationId, deviceCredential) | `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` |
| Keychain access group (the same four items) | the app's default (its application identifier) | `C7NXKNYHK8.com.jonathanecole.msgr.shared`, shared by app + extension |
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
message id only; the extension logs nothing but one line per completed alert — MSGR-4.32-IOS's
`body-reason=<token> error=<type name|none>` (`NotificationBodyReason`), fixed tokens and an error type name only,
written by `NotificationBodyReasonLog` in subsystem `com.jonathanecole.msgr.NotificationService`, category
`notification-body` (SwiftLint exempts only that file from `no_logging_in_notification_service`, and
`notification_reason_log_only` holds it to that one interpolation, which scripts/lint-selftest.sh proves goes red;
reading it: docs/manual-tests.md's MSGR-4.32-IOS section); the extension links no UI code.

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

- Rollback-journal (`DELETE`) mode, never WAL: an idle WAL connection keeps a shared lock on `msgr.sqlite`, and iOS
  kills a suspended app holding one in the App Group (`0xdead10cc`). `busy_timeout` (5 s) makes a transaction wait for
  the other process's instead of failing. Each open converts an older build's WAL file when the other process is closed.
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
  banner for it (since MSGR-4.27-IOS, also each message the app announced). MSGR-11.86-IOS: the app's launch open prunes every marker whose message is no longer in `messages`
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
- MSGR-24.3-IOS: the app never lets a background lease end while its envelope in hand still holds the shared
  `msgr.delivery.lock` (or the notification lock its banner takes). The scene grace's elapse waits (bounded,
  `DeliveryCoordinator.suspensionSettleBudget`) until no envelope is in flight, and the scene's and a push wake's
  expiry wait (bounded, `suspensionExpiryBudget`) until no envelope holds the lock, before storage is suspended; a
  frame read after the scene's stop is left unacked for redelivery. The extension's
  side of this lock is unchanged (docs/push-alerts.md, "No lock held into suspension").
- Extension expiry reserves the original alert's one completion, stops the drain, suspends storage, then delivers
  the original unchanged. It does not wait for an outstanding network response; a late drain cannot rewrite or silence
  that alert. A reused extension process resumes before opening the existing database for its next request. Neither
  process logs this path. The physical-device crash-report check is in docs/manual-tests.md (MSGR-24.1-IOS).
  MSGR-4.27-IOS: the drain's stop also revokes the app's pending post for this push and withdraws its known request
  before storage is suspended.
- MSGR-4.27-IOS: final announcement decisions use a separate `CrossProcessLock` on
  `msgr.sqlite.notifications.lock` beside the database. After its profile and preview lookups, the app takes it,
  rechecks the message's `extension_notified` mark and the active alert drains, then holds it through the async
  banner post and mark. The extension takes the same lock after its drain, through selection / marking or app-banner
  replacement. A suspended socket callback therefore sees an extension rewrite even after the app's alert drain
  has finished, and an in-flight app banner finishes posting before the extension can replace it. These decisions
  never hold the envelope lock. Notification ownership waits for the current announcement to finish, without the
  envelope lock's timeout: an app post taking over 3 s must still finish before the extension replaces it, and a silent
  or legacy wake waiting over 5 s must retain its only banner attempt. The app's callback stays pending (before its
  envelope's ack); after ownership is acquired it rechecks the notification mark and foreground / alert-drain state.
  Stopping the extension cancels its ownership wait; expiry still delivers the original alert, revoking any pending
  app post as described below. If opening or locking
  the notification file fails, the app keeps its sole-banner attempt: it performs the final notified / foreground /
  alert-drain checks and posts and marks without this lock, rather than acknowledging a stored message without its
  notification. The extension retains its original-alert fallback on a lock-file error.
  Profile fetches, app preview lookups and receipt sends stay outside this lock.

## One push, two drains, one notification (MSGR-4.24-IOS, MSGR-4.27-IOS)

The relay's alert push carries `mutable-content` AND `content-available`, so iOS starts this extension AND wakes a
running app for the same push, and both drain the same mailbox under the lock above. Exactly one of them stores each
envelope, so the extension's run answers one of four outcomes (`ExtensionOutcome`) instead of an optional:

| Outcome | When | What the push shows |
|---|---|---|
| `rewrite` | the extension stored a text; or (MSGR-4.27-IOS) the drain ran to its end with nothing new and the app had stored a message nobody announced yet (`MessageStore.newestUnannouncedIncomingMessageID`, bounded by `ExtensionDelivery.appStoredLookback`) | the rewrite (title, gated text, route) — the message's ONE notification; the app's alert drain posts no banner |
| `replaceAppBanner` | (MSGR-4.27-IOS) as `nothingNew`, but the APP's own banner for a recent incoming message is still on screen, even if read (`AppBannerReplacing`: a delivered notification without a push trigger, routed by `NotificationPayload.localMessageIDKey`) — the app's socket / silent-wake banner came first | that banner is removed and the same message's rewrite shown in its place, without a sound — one notification, never an empty content beside the banner |
| `nothingNew` | the drain ran to its end (`DrainResult.completed`), stored no text and nothing unannounced, no stored message is left unannounced and no app banner is on screen to replace — the push carried only receipts / typing, or the message's notification was already dismissed | an empty `UNMutableNotificationContent` (no alert, sound or `userInfo`) |
| `failed` | no container / registration / key / database, the envelope lock held past the wait, a network or storage error, a run stopped by expiry, a drain cut short or one that left a call / sync envelope for the app, or one that stored something no text announces (`DrainResult.storedUnannounced`: an Undecryptable or Unsupported row, a reaction, poison, a blocked sender's envelope) | the ORIGINAL generic alert, so no message is ever left without a notification |

`serviceExtensionTimeWillExpire` still hands back the original. Which stored outcomes are announce-free is one
exhaustive switch with no `default` (`DeliveryCoordinator.isUnannounced`): only a duplicate, a receipt and a typing
indicator. The app-banner replacement path also preserves this failure rule after its asynchronous notification-center
lookup: a stopped run or an unreadable per-banner store check removes the candidate app banner before returning
`failed`, so the original alert replaces that banner rather than standing beside it. Only that candidate's local
notifications are removed. A stop during removal still returns `failed` rather than a successful replacement.
Expiry claims the content handler immediately and stops the run. It never joins a notification-center lookup, removal
or app-post callback: any of these may outlive the extension. Instead, app posts use the stable LOCAL request id
`msgr.message.<local-message-id>` and register their message id before posting in `NotificationBannerHandoff`, beside
the notification lock. Its atomically written `.banner` sidecar contains only that opaque id and registration time;
empty per-message markers in `.revoked` keep concurrent expiries from overwriting each other's revocations. Both use
the database's file protection. The app runs handoff writes, marker reads and cleanup off the main actor while retaining
notification ownership, then rechecks foreground state, alert-drain ownership and preview privacy before posting.
Before starting the mailbox drain, the extension records the committed `processed_envelopes` rowid checkpoint.
If expiry or failure occurs before successful announcement selection, it reads arrivals after that checkpoint through
its already-open store, including notified and read incoming rows. This finds a message the app stored and bannered
while `GET /messages` was held, even though no message existed when the extension started and the app has marked it.
The rowid range excludes pre-existing banners and handles tied or decreasing processing timestamps. An unfetched
alert B cannot withdraw an older message A's sole banner merely because A registered recently: until the drain returns,
that registration cannot associate A with B's alert. A completed drain selects its message before waiting on ownership;
only then may a recent, validated completed app registration supply the fallback replacement candidate.

When a replacement withdraws that banner, it retires the matching `.banner` registration under notification
ownership, before awaiting removal. A later empty drain can then select an older app banner still on screen instead
of selecting the removed banner again and returning `nothingNew`. Retirement preserves other messages' registrations
and all revocations. `SingleNotificationRaceTests.testSuccessiveAlertsReplaceTwoExistingAppBannersInBothToggleStates`
covers two already-announced app banners followed by two alerts, with previews on and off;
`NotificationBannerHandoffTests` covers retirement across reopening and independent revocations.

**Accepted AC1 exception, tracked by MSGR-473: same-message fetch failure.** AC1 puts this one case out of scope. If the
app bannered message A before the extension started and A's own alert then hits a failing or expiring mailbox request,
the checkpoint finds no arrival and the original alert is shown beside A's banner. The relay's alert carries only `aps`
and `msgr.remote-alert` (msgr-server `src/push/push-sender.ts`). At this failure boundary the extension therefore
cannot tell that case from an alert for a DIFFERENT, unfetched message B while A's sole banner is visible. Revoking
the latest registration would drop A's notification for B, which the two-message interruption regressions forbid.
No checkpoint or registration-timestamp rule separates the two. Closing it needs a cross-repo contract: the relay's
alert carries an opaque, content-free envelope correlation that the extension resolves through `processed_envelopes`.
That is MSGR-473 (relay correlation id) plus an iOS follow-up, not this ticket. `SameMessageAlertGapTests` pins today's two
presentations in both arms. Its payload check goes red once the push fixture gains a correlation key. Device
acceptance also remains open (`manual-tests.md`, UNVERIFIED).

Normal failures claim the handler and run the same callback-free withdrawal as expiry.
Expiry revokes that selected message even if the app is still suspended in its final notified lookup and has not
registered yet. Registration preserves an existing revocation; only the callback that consumes it cleans up its own
marker. Most revoked messages are never bannered by the app afterwards, so the app's launch open also removes
revocation markers older than `NotificationBannerHandoff.revocationLifetime` (10 minutes), beside
`pruneExtensionNotified`; recent ones stay for a post this process has not registered yet. Registering or finishing
unrelated message A cannot erase message B's handoff, and expiry for B never revokes
A merely because A registered last. Expiry writes the marker without taking the app's lock or reopening the database, and
issues callback-free removal of that request from both pending and delivered notifications. It also withdraws any
already selected replacement candidate, releases its notification ownership and hands back the original alert.
The app rechecks the durable revocation after its post returns and withdraws a late result before marking and acking.
A post rejected by Notification Center is not marked as announced unless expiry's original alert took over. Its
conversation's banner slot is released for a later message in the same wake, and its row remains eligible for the
extension's store-backed rewrite (`NotificationPostingFailureTests`, both preview states).
A stopped replacement cannot resume its decision after expiry. Thus neither the fallback nor ownership release waits
for a held notification-center callback or mailbox request. A silent / legacy wake without revocation keeps its banner.
`AppBannerInterruptionTests` holds lookup and removal callbacks until AFTER the original content is delivered and
ownership released, in both preview states. It also posts and marks a new app banner DURING a held mailbox request,
then checks failure and expiry withdraw it before the original alert is delivered. Separate two-message cases preserve
an existing A banner when B's unfetched download fails or expires, before any post-drain selection, in both states.
`MessageStoreUnannouncedTests` pins checkpoint selection across notified/read rows, tied timestamps, clock rollback,
and receipt / outgoing / timer exclusions.
`NotificationAnnouncementContentionTests` also expires the extension while
the app owns notification posting, then releases the late post and checks it is withdrawn in both states. It also
parks the app before registration, inside the final notified lookup, and verifies expiry prevents the resumed post;
a two-message case keeps silent message A's pending banner when unrelated alert B expires, in both preview states.
These host tests exercise the handoff; SpringBoard presentation and notification-center cancellation still need the
MSGR-4.27-IOS device run in `manual-tests.md`.
`NotificationAnnouncementFileFailureTests` makes the actual notification-lock path unopenable while storage succeeds,
then checks a silent wake and a registered legacy-token wake each post and mark their sole banner before finishing
their drain and ack.
Read state does not imply that Notification Center dismissed a banner: a recent read message with a delivered app
banner uses `replaceAppBanner`, through the same preview gate. The replacement reads that gate after awaiting banner
removal, so turning previews off, enabling App lock or making settings unreadable during removal hides the text while
keeping the removed banner's message route (`AppBannerReplacementTests`). `NotificationAnnouncementContentionTests`
runs the extension while an app post outlasts its injected envelope wait (production's is three seconds; ownership has
no deadline of its own), with both preview states, and a silent wake while the extension's notification lookup holds
ownership. Presentation counts include even empty push
content, since no filtering entitlement is assumed.
MSGR-4.27-IOS: when the APP stores an envelope first, the extension sees a duplicate (or an emptied
mailbox) and announces the row the app stored instead — a text or attachment message with its gated text, an
Undecryptable / Unsupported / Dropped content row as "New message" — and the app's alert drain
(`handlePush(presentedRemotely: true)`) posts no banner at all, so the push's presentation is the message's one,
toggle-honoring notification in either ordering (pinned by `SingleNotificationRaceTests`, `RemoteAlertDeliveryTests`).
The `extension_notified` table now means "already had its one notification": the app's silent-wake / socket banners
and its in-app cue mark what they announced, and the store-backed lookup takes only incoming, unread rows processed
within `appStoredLookback` (10 minutes), so neither an app-bannered message nor an old row from before this ticket is
ever announced again. The appended `v21_notification_lookup` migration adds the covering
`processed_envelopes_processed_at(processed_at DESC, guid)` index. The lookup starts at this indexed time range and
probes each envelope's message by its unique guid, preserving the processing-time / message-rowid ordering without
scanning historical messages (`MsgrMigrationNotificationLookupTests` pins the query plan and upgrade preservation).
Envelopes that add no row — a reaction, edit or pin, poison, a blocked sender's envelope — get the
original alert only when the extension stores them itself; stored first by the app they add no notification, as no
message row arrived.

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
it a device may still show the relay's original alert (or an empty banner) for a `nothingNew` push. Beside the app's
own banner that was the MSGR-4.27-IOS duplicate (the first, toggle-ignoring notification); MSGR-4.27-IOS removes it by
never relying on that suppression for a message — the app no longer banners an alert push, and the extension announces
what the app stored, and replaces (removes, then re-presents silently) a banner the app already posted for it — so
`nothingNew` remains only for a push with no notification of its message on screen (receipts / typing, which the relay
does not alert for, or a banner the user already dismissed), where a displayed empty content duplicates nothing.
The entitlement stays undeclared deliberately; once Apple grants it, add it under the target's
`entitlements.properties` in project.yml. The device check is docs/manual-tests.md's MSGR-4.27-IOS section.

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
on team C7NXKNYHK8 with App Groups enabled (2026-11-03); the TestFlight archive's automatic signing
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
