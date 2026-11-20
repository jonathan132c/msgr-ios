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
   `msgr.sqlite` with its own connection (WAL mode; it never creates the file);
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

The lock covers only the duplicate check, decrypt and commit: it is released
before the delivery receipt goes over the network. With the text hidden (App
lock on, or "Show message text" off), the newest stored message names the
notification; the title is still the conversation's — App lock hides the text,
not the sender (docs/notification-extension.md).

`ExtensionDelivery.run` answers one of three outcomes (MSGR-4.24-IOS):

- `rewrite` — the alert is rewritten as above;
- `failed` — expiry (`serviceExtensionTimeWillExpire`) and every failure — no
  container, no registration or key readable, no database, the app holding the
  lock past its wait, a network or storage failure, a run stopped by expiry —
  and a drain that did not reach its end (out of time, a call / sync envelope
  left for the app) or stored something no text announces (an undecryptable
  envelope, an Unsupported row, poison): the ORIGINAL generic alert is handed
  back unchanged; its tap opens Chats;
- `nothingNew` — the drain ran to its end and stored nothing to announce (the
  app's wake already stored the push's envelopes, so they are duplicates or
  gone; or the push carried only receipts / typing): the extension completes
  SILENTLY with an empty content — no alert, no sound, no `userInfo` — so iOS
  shows nothing for that push (Signal's pattern).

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

## The app's own banner

The relay's push carries `mutable-content` AND `content-available`, so the same
push also wakes the app, and the app delegate passes the alert signal to the
production drain. If the app drained an alert push's message first, it posts
that message's banner — the text while a preview is allowed, else "New
message" (MSGR-4.20-IOS, MSGR-4.24-IOS); the extension then finds nothing new
and shows nothing, with no sound, so the message has exactly one notification
in either ordering of the race, and the wake's first banner plays the push's
one sound (later banners of the same wake are silent). An Undecryptable or
Unsupported row the app stored first gets a "New message" banner the same way,
so it is never left without a notification. A message the extension
announced is never bannered by the app (`extension_notified`). Silent pushes and
background socket delivery keep their local notification path. The app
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
display on a physical phone: see "MSGR-4.21-IOS — locked-device preview" in
docs/manual-tests.md. Security tradeoff: docs/notification-extension.md.

OS notification permission, Focus and system delivery policy still apply. Apple
does not guarantee delivery of silent background notifications:
[Pushing background updates](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app).
