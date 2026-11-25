# Remote message alerts

The upgraded app registers `alertNotifications: true` with its ordinary APNs
token. The matching relay then sends a visible, mutable `msgr` / `New message`
alert carrying `msgr.remote-alert: true` and no message content.

## Notification Service Extension (MSGR-4.21-IOS)

Before iOS shows that alert it runs the app's Notification Service Extension
(`NotificationService.appex`, all of it in the `MsgrNotificationService`
package library). The extension:

1. hands any push without the marker back untouched;
2. reads the registration and `dbKey` from the shared keychain access group
   (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so this works while the
   phone is locked after its first unlock) and opens the App Group's existing
   `msgr.sqlite` with its own connection (rollback-journal mode; it never creates the file);
3. drains `GET /messages` through the app's own `DeliveryCoordinator` and
   `EnvelopeProcessor` — decrypt, one transaction, ack only after commit —
   processing each envelope under the App Group's `CrossProcessLock`, which the
   app's delivery takes too, so the two processes never decrypt the same
   envelope; it skips a call or own-device sync envelope, unacked (only the
   app can act on those), goes on with the later envelopes, and downloads no
   attachment;
4. rewrites the alert: title = the conversation's title trimmed of surrounding
   whitespace and newlines, or "Unknown" when absent or blank (MSGR-11.86-IOS,
   `NotificationPayload.title(from:)`, pinned equal to the app's title rule);
   body = the newest decrypted text ONLY when "Show message text" is stored on and the stored App
   lock flag is off (the same fail-closed `NotificationPreviewGate` the app
   uses; an extension has no lock controller, so an enabled lock counts as
   requiring authentication), else "New message"; `threadIdentifier` = the
   title; `userInfo` = the stored message's random local id ONLY, so a tap opens
   that conversation through `NotificationRoute` (after unlock under App lock);
5. marks the message it announced as extension-notified, so the app never posts
   a second banner for it (a stored message it did not name is never marked).
   At app launch, after deleting expired messages, markers whose message is no
   longer stored are pruned in one write; markers for stored messages remain
   (MSGR-11.86-IOS, `MessageStore.pruneExtensionNotified`).
   Since MSGR-4.27-IOS the same table means "this message already had its one
   notification": the app marks what its own banner (or, while active, its
   in-app banner / cue) announced, too.

The lock covers only the duplicate check, decrypt and commit: it is released
before the delivery receipt goes over the network. With the text hidden (App
lock on, or "Show message text" off), the newest stored message names the
notification; the title is still the conversation's — App lock hides the text,
not the sender (docs/notification-extension.md).

`ExtensionDelivery.run` answers one of four outcomes (MSGR-4.24/4.27-IOS):

- `rewrite` — the alert is rewritten as above; since MSGR-4.27-IOS also when
  the drain ran to its end with nothing new because the APP's wake stored the
  push's message first: the extension then announces the newest stored
  message nobody announced yet (an incoming, unread text, attachment message
  or Undecryptable / Unsupported / Dropped content row, processed within the
  last `ExtensionDelivery.appStoredLookback`, not in `extension_notified`)
  through the same gate, and marks it;
- `failed` — expiry (`serviceExtensionTimeWillExpire`) and every failure — no
  container, no registration or key readable, no database, the app holding the
  envelope lock past its wait, a network or storage failure, a run stopped by expiry —
  and a drain that did not reach its end (out of time, a call / sync envelope
  left for the app) or stored something no text announces (an undecryptable
  envelope, an Unsupported row, poison): the ORIGINAL generic alert is handed
  back unchanged; its tap opens Chats. A stop or storage failure after the
  asynchronous app-banner lookup also keeps this fallback;
- `replaceAppBanner` (MSGR-4.27-IOS) — nothing is left unannounced because
  the APP already bannered the push's message (a backgrounded socket or a
  silent wake) and that banner is still on screen, even if the message is now
  read: the extension removes the
  app's banner (a local, non-push notification routed to the message) and
  shows the same message's rewrite in its place, through the same gate, with
  no second sound;
- `nothingNew` — the drain ran to its end, stored nothing to announce,
  found no stored message still unannounced and no app banner on screen to
  replace (the push carried only receipts / typing, or the message's
  notification was already dismissed): the extension completes with
  an empty content — no alert, no sound, no `userInfo`. Without the
  Notification Filtering entitlement iOS may still display something for it
  (docs/notification-extension.md), which is why MSGR-4.27-IOS keeps every
  message whose notification is on screen out of this case.

Nothing is dropped (what was not acked stays queued for the app) and nothing in
the extension logs (SwiftLint `no_logging_in_notification_service`).

## Suspension and retry (MSGR-24.1-IOS)

Scene backgrounding holds a background task until the ten-second delivery grace
has closed the socket. Storage is suspended before that task ends, including
expiry. Foreground entry resumes storage before launch recovery or database-using
services run. A background push acquires protection and resumes before resolving
the delivery stack, even before a scene exists; it suspends before its final
background task ends. Overlapping wakes and scene grace share this lifecycle,
and a foreground arrival prevents an old completion from suspending active services.
Cancelling the scene grace also cancels its socket timer. An expired drain ignores
a late response, including an empty page, and skips post-drain database work.
PushKit uses the same protection before resolving its call bridge and keeps it
through the pull; reporting the call and completing PushKit remain synchronous.
If registration finishes while its scene is backgrounded, service installation
waits for the next active scene and its storage resume; completion does not
discard any scene or push lease. A call can keep ringing after its VoIP pull
ends. Later CallKit answer, decline, end and reset work acquires its own lease
and resumes before accessing Signal stores, then suspends before the final
background lease ends. An action's expiry cancels its work, and a foreground
arrival invalidates the old expiry without suspending active services.
Every encrypted call step also acquires protection before resolving its sender
and resumes storage before the Signal write. This includes trickled ICE arriving
after Answer returns or after the call connects. Each send releases its lease
on completion or expiry; overlapping scene, push and action leases still prevent
premature suspension, and foreground completion keeps active storage resumed.

Both app and extension database connections observe suspension notifications.
An interrupted write rolls back, releases the delivery lock, and is never acked;
the next resumed drain stores its redelivery exactly once. Extension expiry
reserves its one original-alert completion, stops the drain, suspends storage,
then delivers that original with its title, body, sound, badge and metadata
unchanged. A late drain cannot replace it, and the next extension request resumes
before opening storage. Nothing in these paths logs. The twenty-cycle physical
device check and crash-log exports are in docs/manual-tests.md (MSGR-24.1-IOS).

### No lock held into suspension (MSGR-24.3-IOS)

Suspending storage releases SQLite's locks, but not the App Group `flock`s the
app takes itself: `msgr.delivery.lock` while one envelope is checked, decrypted
and committed, and the notification lock while its banner is decided. Stopping
the socket or a drain only prevents further envelopes, so the envelope in hand
could still hold one when the lease ended — iOS then kills the suspended app with
`0xdead10cc` and shows the crash report. Every path that ends a lease therefore
waits for it first. The scene grace's elapse returns only once no envelope is in
flight, at most `suspensionSettleBudget` (8 s). The scene's expiry
(`stopBackgroundWork`) and a push wake's expiry (`stopDrainForSuspension`) run in
the expiration handler, where iOS kills an app that does not end the task soon:
they wait only for an envelope that holds the lock (one still polling it, or
queued at the gate, holds nothing), at most `suspensionExpiryBudget` (1 s). After
the scene's stop, a frame the socket had already read, or an envelope that wins
the lock only then, is refused unacked (it is redelivered); the next foreground or
drain admits envelopes again. An attachment
download runs after the ack, outside both locks, and is not waited for. Pinned by
DeliveryCoordinatorSuspensionTests (expiry, grace completion, push expiry, late
frame); the device check is in docs/manual-tests.md (MSGR-24.3-IOS).

## The app's own banner

The relay's push carries `mutable-content` AND `content-available`, so the same
push also wakes the app, and the app delegate passes the alert signal to the
production drain. MSGR-4.27-IOS: an alert push's drain
(`handlePush(presentedRemotely: true)`) stores and acks but posts NO banner —
the push's own presentation is the message's one notification, in either
ordering of the race: the extension's rewrite of what it stored, or of what
the app stored first (an Undecryptable or Unsupported row as "New message"),
or, when the extension fails, the relay's original alert. Before MSGR-4.27-IOS
the app bannered here and relied on the extension's empty content being
suppressed, which a device without the Notification Filtering entitlement does
not reliably do: the push's generic, toggle-ignoring alert can show beside the
app's toggle-honoring banner — the duplicate. A multi-message wake now shows
one notification naming the newest unannounced message (the extension-first
ordering always did); each later push of the burst names the next one.

Silent pushes, the legacy `alertNotifications: false` fallback and background
socket delivery keep their local banner (the text while a preview is allowed,
else "New message", one sounding banner per conversation per wake), and mark
each message they announce in `extension_notified`, as the in-app cue does
while the app is active, so a later alert push's extension never announces it
again; if the relay still pushes for it, that push REPLACES the app's banner
(`replaceAppBanner` above) instead of standing beside it. A message the
extension announced is never bannered by the app. A banner is marked only after
Notification Center accepts its request (or expiry's original alert takes over).

A replacement retires the removed banner's registration while holding notification
ownership, before awaiting removal. Two successive alerts can therefore replace
two existing app banners, newest then older, rather than selecting the removed
newest banner again and returning empty content beside the older banner. Both
preview states have a focused regression in `SingleNotificationRaceTests`.

A rejected post leaves the message unannounced and frees the conversation's
banner slot, so a later message in the same wake can still notify and the
extension can still rewrite the rejected message's alert push
(`NotificationPostingFailureTests`). A callback whose preview
lookup overlaps an alert drain rechecks both the drain and that message's
notification mark after its lookups, even when the alert drain has finished.
The final check, async banner post and mark hold a separate cross-process
notification lock (`msgr.sqlite.notifications.lock`, beside the database).
The extension holds the same lock while selecting and marking its rewrite or
replacing an app banner, so an in-flight app post finishes before replacement.
This notification-ownership wait has no envelope timeout: a pending app post
must not cause a second, original alert after 3 s, and a silent / legacy wake
must not abandon its only banner after 5 s. Its callback stays pending until
ownership is available, then rechecks whether the message still needs a banner.
Stopping the extension cancels its wait; system expiry keeps the original-alert
fallback. If a stop or a per-banner storage failure interrupts replacement, the
candidate app banner is removed before that original alert is delivered. Expiry
claims the handler immediately, revokes its selected message's app post through a durable
`NotificationBannerHandoff` beside the lock, and removes its stable LOCAL request
(`msgr.message.<local-message-id>`) from pending and delivered notifications.
It also withdraws an already selected replacement candidate and releases its
notification lock. These removals need no notification-center callback: expiry
returns the original without joining a held lookup, removal, post or mailbox
request. Before the mailbox drain starts, the extension records the committed
envelope insertion position. If no message has been selected when the drain fails
or expires, cleanup reads only incoming messages committed after that checkpoint
through its already-open store, including messages the app has already bannered
and marked. Thus a banner posted during a held download is withdrawn before the
original alert, while an older message A's banner survives an unfetched alert B's
failure or expiry. A recent registration alone cannot associate A with B's alert.

**Accepted AC1 exception, out of scope and tracked by MSGR-473:**
when that pre-existing banner belongs to the failed alert's SAME message, the
original alert is shown beside it. The relay's alert carries only `aps` and
`msgr.remote-alert` (msgr-server `src/push/push-sender.ts`), so this state is
indistinguishable from the separate-message case above, and no checkpoint or
registration-timestamp rule separates them. Closing it needs a cross-repo
contract: the relay's alert names an opaque, content-free envelope correlation
the extension resolves through `processed_envelopes`. That is MSGR-473
(relay correlation id) plus an iOS follow-up, not this one. `SameMessageAlertGapTests` pins today's
behaviour and goes red when the payload fixture gains a correlation key.

The insertion position also distinguishes arrivals with equal processing times
or a clock that moves backward. A completed drain selects its message before
the extension waits for notification ownership;
revocation survives even when the app has not registered yet because its final
notified lookup is suspended. Registration never clears another pending handoff:
expiry for alert B cannot revoke silent message A's independent banner just
because A registered last. All app-side handoff file work runs off the main actor,
with foreground, alert ownership and privacy rechecked before posting. When a late
app post returns, the app observes the revocation and withdraws it before marking
and acking, then clears only its own consumed marker. Ordinary silent / legacy wakes
retain their sole banner. Host regressions hold the callbacks until after expiry has
delivered; SpringBoard cancellation remains part of the device acceptance run.
If opening or locking the notification file fails on a silent or legacy wake,
the app still performs the final notification / foreground / alert-drain checks
and posts and marks its banner without the lock; a file error must not turn a
successful drain and ack into a missing sole notification.
Reading a message does not dismiss a visible banner, so the extension
also replaces read messages' app banners through the preview gate.
The replacement reads the stored privacy settings after the notification center
finishes removing the app banner, so a privacy change during removal cannot reuse
an earlier preview; the title and tap route still name the same message.
The app's profile and preview lookups and envelope processing never hold this lock.
The fallback's processing-time bound uses the covering
`processed_envelopes_processed_at` index (`v21_notification_lookup`); it starts
at recent envelopes and probes messages by guid rather than scanning history.
The app
re-fetches its live lists on every foreground (`MsgrDatabase.notifyExternalChanges`),
so what the extension stored shows at once, exactly once.

During a push wake, the app coalesces banners by their final display title
(MSGR-11.97-IOS). Once a title has notified, later rows with that title skip
preview preparation, including the stored privacy settings and message-text
reads. A row whose conversation has a title stops right after that title
lookup, before the extension-notified read. An untitled conversation's row
still checks extension-notified state and waits the bounded profile refresh,
because its final title is the coalescing key. The early
check reserves nothing: final admission after preview preparation handles
overlapping lookups, and only an admitted banner consumes the wake's first
sound. Undecryptable, Unsupported and Dropped content backlogs keep their first
generic banner and its original message route; every envelope still commits
and is acknowledged. The coordinator already releases its FIFO gate and the
cross-process lock before awaiting notification work. The callback remains
awaited so notification work finishes before the push wake clears its state.

The token request falls back to the legacy body if an older server rejects the
new capability. Deploy the server before distributing the new TestFlight build.
Until a phone installs and opens that build, it retains silent-only delivery
(and its store has not moved to the App Group yet, so the extension shows the
generic alert).

Automated checks exercise real encrypted messages through the extension's
production entry point and the app's drain, the token-upload wire body, legacy
fallback, duplicate suppression and tap routing. They do not establish APNs
display on a physical phone: see "MSGR-4.27-IOS — single toggle-honoring notification" in
docs/manual-tests.md. Security tradeoff: docs/notification-extension.md.

OS notification permission, Focus and system delivery policy still apply. Apple
does not guarantee delivery of silent background notifications:
[Pushing background updates](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app).
