# MSGR-20 device proof and validation

## Current validation — 2026-10-16

The conversation scrolling regression was reproduced on an iPhone 15 / iOS 17.5 simulator:
the second locally stored outgoing message remained below the visible message list.
The repair scrolls after asynchronous message updates and viewport changes. The same UI
test now passes opening a 60-message conversation, showing the keyboard, sending three
messages and reopening the conversation. This is simulator evidence, not an attended phone trial.

The branch also preserves both independently shipped database histories: TestFlight
profiles/discoverability and main attachments/groups. Upgrade tests retain existing history,
profile keys and privacy choices and check foreign keys and repeat migration. Group decryption
and sender-key distribution now share the atomic message/GUID transaction; a failed message
save rolls back the sender-key ratchet and the same ciphertext retries exactly once.

Production APNs notification display and first reopen on the repaired release remain
**unverified**. The historical trials below retain their original outcomes; earlier successes
do not supersede the later failure. No new physical-device pass is claimed.

## Current release follow-up: 0.16.1 (16.1)

The operator installed the corrected TestFlight release on Kate’s phone. This is release commit
`e20c05fe34321f2eb45d8c230e605dc2c801c0c8`, whose complete tree matches PR head
`ede857c752e8dc1c66f950c60fc2f7edbd9550d6`. Build 0.15.1 (15.1) had been cut from main
without this PR and is not evidence for this feature.

The attended request was: “On Kate’s phone, leave msgr in the background on the unlocked
Home Screen for 60 seconds, then send a message from the other phone. What exact notification
title/body appears, does tapping open the existing conversation, and is the message present
exactly once?” The operator replied: **“It works. I verified”**.

The operator subsequently identified the recipient as an **iPhone 17 on “latest iOS”** and
confirmed the notification showed the sender’s name as title and **“New message”** as body.
A numeric OS version and screenshot were not supplied.

**The initial success does not complete acceptance.** The operator then reported that after
leaving the app, incoming messages remained Sent at the sender, reopening showed the
phone-number registration screen, and only a full force quit/relaunch restored delivery.
This new report supersedes the earlier successful normal-background trial for AC8.

Code diagnosis found that `CredentialStore.launchState()` classified all Keychain read failures
as `needsRegistration`, and the shell kept that route without retrying on foreground or unlock.
A locked background cold launch can therefore latch the phone-number screen even though the
account remains stored. The exact Keychain status on Kate’s phone has not been captured.
A regression reproduced the incorrect registration route for `errSecInteractionNotAllowed`
(-25308) before the repair. Secure reads now wait when unavailable, preserve the account,
and retry on startup, foreground, protected-data availability and an explicit retry action.
Keychain accessibility remains `WhenUnlockedThisDeviceOnly`.

The repaired source requires a new TestFlight build and an attended background/lock → incoming
message → unlock/open trial without force quitting. The account, conversations, notification
title/body and single-message delivery must be checked again. Build 16 cannot prove the new
startup recovery behavior.

## Build 17 failed follow-up and delivery repair

TestFlight 0.17.1 (17.1), source `f6217165397f955be214771717047f90ee6b675e`,
failed the attended follow-up. The operator sent two messages; one arrived, the
first appeared as an undecryptable message, and no push notification appeared.
Reopening still asked for a phone number. The operator's reported version was
`0.171.1`; CoreDevice separately confirmed 0.17.1 (17.1) on the connected iPhone
17 Pro. That metadata alone does not identify it as the operator's recipient.
These failures supersede earlier passing notification reports. AC8 remains open.

A real-ciphertext regression forced the first incoming-message save to fail after
decryption. The old implementation retained its advanced session, then stored an
undecryptable placeholder on replay while the second text succeeded. The repair
commits protocol-state changes and message acceptance together through a scoped
LibSignal StoreContext on the same SQLCipher connection. Failure rolls both back;
network receipts and transport ACKs remain after commit. Tests also cover ordinary
ciphertext after a database close/reopen, protocol-store callback failure, duplicate
replay and unchanged identity-change trust behavior. This reproduces a compatible
failure mechanism; no device storage failure has been directly observed.

Fixed startup reason identifiers now distinguish protected data unavailable, read
failure, missing registration and invalid registration, as well as the prekey
re-register state and the explicit re-register action. The shell logs only those
closed enum values under `com.jonathanecole.msgr` / `startup`. It never logs a
credential, phone, address, key, item name, message or underlying error. Startup
routing and credential-validation policy are unchanged: the purpose is to capture
the actual next device decision rather than infer another Keychain cause.

A separate server regression found that a registered but non-acknowledging socket
suppressed push. The server repair checks durable pending mail after an ACK grace
and preserves ordinary wake debounce with a trailing recheck. Its proof uses real
Postgres, HTTP enqueue and a real WebSocket left unacknowledged; a provider test
sender records the content-free wake before the receiving client's ACK deletes mail.
This is automated transport evidence, not evidence that Apple displayed a banner.

The next release must pass the attended normal-Home-Screen trial again, preserving
the existing account and conversation, decrypting both messages exactly once, and
showing the sender name / generic New message notification with the correct tap route.
No acceptance, merge or successful phone result is claimed by these repairs.

## Historical build-12 trial


This records the attended follow-up to `manual-tests.md`. Times are America/Vancouver.
The tested code was commit `261dc019b7fe5921c640b6dec13ebe39b30aba0b`, TestFlight
0.1.0 (12), on an iPhone 15 Pro sender and an iPhone 17 Pro recipient, iOS 26.7.1 (23H30).
The tested commit is the branch HEAD before this documentation-only proof update. Its commit
subject is `fix: complete WebSocket ping callbacks only once (MSGR-20)`; it includes the
once-only ping continuation fix and its regression tests. That statement applied to the build-12 trial only; subsequent application changes required the current release follow-up above.
The iPhone 15 used a separate synthetic test account. The original recipient's backend
registration, device identity and public identity key were verified unchanged after setup.
No server code, push payload or Keychain protection class was changed.

## Setup interruption and recovery

During sender setup the operator updated or reinstalled the recipient app, confirmed in
the attended conversation. CoreDevice and TestFlight then reported build 13. The previous
local profile and five conversations were no longer visible, and incoming messages were
undecryptable. This interrupted trial is not a passing upgrade-preservation test.

Build 12 was reinstalled and independently checked with CoreDevice. The recipient's test
profile was saved again. The existing test conversation's Reset secure session action was
used, followed by an outgoing recovery message from the recipient. The sender decrypted
that message and resolved the encrypted profile name `MSGR Test 17` in its header.
The recipient then decrypted the sender's reply and resolved `mSGR Test 15`, including
the `MT` avatar initials, in the existing conversation. The sender observed read receipts.

## Background notification and tap

Both devices had APNs token registrations. The server's configured APNs environment was
`production` and its topic was `com.jonathanecole.msgr`. The recipient's in-app Notifications
screen reported On. The operator had previously confirmed iOS banners enabled.

| Trial | Observation |
| --- | --- |
| 08:53, recipient locked after Mirroring disconnected | No banner reported; foreground open decrypted the message and updated the existing conversation's profile name. |
| 08:58, recipient unlocked on Home Screen, app backgrounded beyond 30 seconds | Initially no banner. A diagnostic content-available wake through the deployed APNs sender was accepted by Apple; the pending mailbox count changed from one to zero. The operator then confirmed a notification appeared and tapping opened the existing conversation. Its title/body were not independently read in this trial. |
| 09:02, normal app send, recipient unlocked on Home Screen beyond 30 seconds | Sent `MSGR20 final 15` through the normal app path, with no additional diagnostic wake. Asked the operator whether the title was `mSGR Test 15`, body `New message`, and tap opened the same conversation. The operator answered: “It worked, but can we make the body the actual message, instead of just saying new message?” The sender subsequently showed Read. The operator later explicitly confirmed: “Yes, that was the title and body.” |

At 09:11, recipient inspection showed the final message exactly once in the existing test
conversation. At 09:12, the chat list contained one `mSGR Test 15` conversation with `MT`
initials. This records the no-loss/no-duplicate observation independently of the sender
read receipt. The recipient was on Home Screen for more than 30 seconds before the 09:02
send; an exact stopwatch duration was not recorded.

The final normal-send trial is the attended notification-display/tap result. The earlier
APNs acceptance alone is not treated as proof of a visible notification. No claim is made
that background delivery is immediate or guaranteed. The user's request for actual-message
previews is a subsequent behavior change; build 12 intentionally uses the generic body.

## Limits

- The locked trial behaved consistently with the existing `WhenUnlockedThisDeviceOnly`
  limitation. This ticket does not loosen that protection.
- System-terminated and user-force-quit states were not independently exercised in this
  attended run. Their documented limitations remain; they are not recorded as passes.
- The earlier build-8 upgrade observations and automated migration tests remain separate
  evidence. The interrupted reinstall trial above cannot prove history preservation.
- Profile retry, keyless decryption rejection, discovery batching and permission denial
  rely on the automated production-path tests and six-phase gate already run on this commit.
