# Manual tests

End-to-end steps that need a live server or a human, run before a release and when the flow they cover changes.
Everything that can be automated lives in `swift test` and `make uitest`; these are the remainder.

## MSGR-4.2-IOS — register against a local server

Proves the whole registration path against a real msgr-server: number → SMS code → `POST /registration` → the
Keychain → the tab shell. The app refuses `http:` (`MsgrBaseURL` and strict ATS), so the local server sits behind a
local TLS proxy whose root CA the simulator trusts.

**Actions**

1. Run msgr-server locally with the log verification sender, so codes are written to its log instead of sent by SMS:
   `VERIFICATION_SENDER=log` plus the server's usual local settings (it listens on `localhost:8080` below).
2. Front it with TLS: `caddy reverse-proxy --from localhost:8443 --to localhost:8080`. Caddy creates a local root CA
   on first run (`caddy trust` prints where; on macOS it is
   `~/Library/Application Support/Caddy/pki/authorities/local/root.crt`).
3. Boot the simulator (`xcrun simctl boot "iPhone 15"`), reset its Keychain so no earlier credential routes past
   registration (`xcrun simctl keychain booted reset` — Keychain items survive deleting the app), then trust that
   root there: `xcrun simctl keychain booted add-root-cert "<path to root.crt>"`.
4. Build and run against it: `make xcodeproj`, then
   `xcodebuild -project Msgr.xcodeproj -scheme Msgr -destination 'platform=iOS Simulator,name=iPhone 15' MSGR_BASE_URL=https://localhost:8443 build`
   and launch Msgr on that simulator (or set `MSGR_BASE_URL` in the scheme and Run from Xcode).
5. On the number screen, type a test number (e.g. `+1 555 010 1234`) and tap **Continue**.
6. Read the 6-digit code from the server's warn-level log line for that session.
7. Type the code on the code screen and tap **Verify**. (If the number has a registration lock, enter its PIN.)
8. Quit the app and launch it again.

**Expected observation**

- After step 7 the app lands on the **Chats** tab: the "Chats" title is shown and the tab bar (Chats, Calls,
  Stories, Settings) is visible.
- After step 8 the app opens straight on the Chats tab; registration is not shown again.
- Neither the number nor the code appears in the Xcode console or the device log.

## MSGR-4.3-IOS — storage print lint rule

Proves the `make gate` lint leg refuses a logging call in `MsgrStorage`, where record bytes, keys and addresses live
(the `no_logging_in_storage` SwiftLint custom rule). `scripts/lint-selftest.sh` automates the same proof on every
gate run; this is the human-visible version.

**Actions**

1. Add a `print(record)` under `Sources/MsgrStorage`: create `Sources/MsgrStorage/ManualLintPlant.swift` containing

   ```swift
   import Foundation

   func manualLintPlant(_ record: Data) {
       print(record)
   }
   ```

   It must compile (a bare `print(record)` with no `record` in scope fails `swift build` first and never reaches the
   lint leg).
2. Run `make gate`.
3. Revert: `rm Sources/MsgrStorage/ManualLintPlant.swift`, then `git status` shows a clean tree.

**Expected observation**

- `make gate` exits non-zero. `swift build` and `swift test` pass; the `swiftlint lint --strict` output names the
  custom rule at the plant: `ManualLintPlant.swift:4:5: error: No logging in MsgrStorage Violation: No logging in
  MsgrStorage: record bytes, keys, addresses and acis never reach a log. (no_logging_in_storage)`.
- After step 3, `swiftlint lint --strict` passes again.

## MSGR-4.4-IOS — live prekey upload

Proves the device publishes a full, correctly signed prekey set to a real msgr-server after registration, and that a
second device fetches a bundle whose signatures verify. `PreKeyManagerInitialBatchTests` pins the same shape against a
stub on every `swift test`; this is the live version.

**Actions**

1. Do steps 1–7 of "MSGR-4.2-IOS — register against a local server" above (local msgr-server with
   `VERIFICATION_SENDER=log`, caddy TLS on `localhost:8443`, simulator Keychain reset and root trust, a DEBUG build with
   `MSGR_BASE_URL=https://localhost:8443`, register). Leave the app running and wait until the **Finishing setup…**
   banner over the Chats tab disappears.
2. Pause in Xcode (DEBUG only). Read the registered credential into a debugger-local variable; declarations below
   suppress result printing. Do not use `po`, print the credential, or copy its password into a terminal.

   ```text
   expr -l Swift -- import MsgrSecurity
   expr -l Swift -- import MsgrRegistration
   expr -l Swift -- import MsgrAPI
   expr -l Swift -- import Foundation
   expr -l Swift -- let $launch = CredentialStore(keychain: MsgrKeychain()).launchState()
   ```

3. Start the count request, then resume (`continue`). Only the two non-sensitive counts are printed; errors are
   deliberately not printed. Keep TLS validation enabled and the simulator's local root trusted.

   ```text
   expr -l Swift -- let $countTask = Task { if case let .registered(credential) = $launch, let url = URL(string: "https://localhost:8443") { do { let counts = try await MsgrClient(baseURL: url, credential: credential).preKeyCount(); print(counts.oneTime, counts.pqOneTime) } catch {} } }
   continue
   ```
4. Register a second device with curl (number `+15550101235`, a throwaway identity key and password):

   ```sh
   SID=$(curl -s -X POST https://localhost:8443/v1/registration/session -H 'Content-Type: application/json' \
     -d '{"number":"+15550101235"}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["sessionId"])')
   curl -s -X POST "https://localhost:8443/v1/registration/session/$SID/code" -H 'Content-Type: application/json' \
     -d '{"transport":"sms"}'
   # read the 6-digit code for this session from the server log
   curl -s -X PUT "https://localhost:8443/v1/registration/session/$SID/verify" -H 'Content-Type: application/json' \
     -d '{"code":"<code>"}'
   IK=$(python3 -c 'import base64,os; print(base64.b64encode(b"\x05" + os.urandom(32)).decode())')
   PW2=$(python3 -c 'import base64,os; print(base64.b64encode(os.urandom(32)).decode())')
   ACI2=$(curl -s -X POST https://localhost:8443/v1/registration -H 'Content-Type: application/json' \
     -d "{\"sessionId\":\"$SID\",\"identityKey\":\"$IK\",\"registrationId\":42,\"device\":{\"name\":\"curl\",\"password\":\"$PW2\"}}" \
     | python3 -c 'import json,sys; print(json.load(sys.stdin)["aci"])')
   ```

5. Pause again. Fetch the first device’s bundle as the second device from a debugger-created request: use the first
   credential’s debugger-local aci to form `/v1/keys/<aci>/1` and the second device’s credential for authentication.
   Write only the returned public bundle to the app's temporary directory, then copy it from the simulator container
   to the Mac's `/tmp/bundle.json`; never print the URL or either credential. Resume to let the task finish.
6. Verify it: `MSGR_LIVE_BUNDLE=/tmp/bundle.json swift test --filter LiveBundleVerificationTests`.

**Expected observation**

- Step 3 prints `100 100` (the one-time EC and PQ counts, respectively).
- Step 5's `/tmp/bundle.json` carries `identityKey` and one device with `signedPreKey`, `preKey` and `pqPreKey`.
- Step 6 reports the test as passed, not skipped: `signedPreKey.signature` verifies against `identityKey` over the
  33-byte key, and `pqPreKey.signature` verifies over `0x08 || publicKey` (the key itself is 1568 bytes).
- No key, aci or password appears in the Xcode console or the device log at any point.

## MSGR-4.6-IOS — two-device text round trip

Optional live check of the encrypted send / receive path against a real msgr-server with the MSGR-1.6-SERVER message
routes. `MessageRoundTripTests`, `EnvelopeProcessorTests`, `MessageSenderDeviceMismatchTests` and
`ReadReceiptPreferenceTests` prove the same path with two in-process identities on every `swift test`; this is the
live version. Receiving on a device arrives with MSGR-4.7-IOS (the websocket and the `GET /messages` pull path):
with it, B shows A's `hello` live while open, and "MSGR-4.7-IOS — APNs sandbox wake" checks the backgrounded case.

**Actions**

1. Do steps 1–7 of "MSGR-4.2-IOS — register against a local server" on two simulators (A and B, two numbers) and wait
   until **Finishing setup…** disappears on both (each device's prekeys are published).
2. Read B's aci as in step 2 of "MSGR-4.4-IOS — live prekey upload".
3. On A (a DEBUG build): Chats → **New message** → paste B's aci into **Developer: ACI** → **Open**. The conversation
   screen opens with B's header ("Unknown" until profiles land).
4. Type `hello` and tap **Send**.
5. On the server, read the queued envelope for B: `curl -s -u "$ACI_B.1:$PW_B" https://localhost:8443/v1/messages`.

**Expected observation**

- After step 4 the outgoing bubble shows its time, then `· Sent` once the server accepted the batch.
- Step 5 lists one envelope from A of type `prekey` whose base64 `content` does not decode to anything containing
  `hello`; the server log shows no message body.
- Nothing typed in the composer appears in the Xcode console or the device log.
- Screenshot / screen-recording blocking on the conversation screen is checked by "MSGR-4.8-IOS — block
  screenshots".

## MSGR-5.5-IOS — two-device photo, voice and view-once round trip

Optional live check of attachments against a local msgr-server with the MSGR-5.1-SERVER attachment routes and an
object store configured. `AttachmentSendTests`, `AttachmentReceiveTests`, `AttachmentCipherTests` and
`ImageMetadataStripperTests` prove the same path in-process on every `swift test`; `AttachmentFileProtectionTests`
(app-hosted) and `ConversationAttachmentUITests` cover the simulator legs. `AttachmentFileProtectionTests` reads the
protection attribute back on every run, but the iOS simulator reports none at all (measured on iOS 17.5, even for a
file written with `.completeFileProtection`), so there it can only check the class the store applied. Running it on a
device (`xcodebuild test -only-testing:MsgrAppTests/AttachmentFileProtectionTests -destination 'platform=iOS,id=<udid>'`,
signed) asserts `NSFileProtectionComplete` itself; step 8 is the locked-device check.

**AC4's protection-class leg is device-only evidence.** A simulator run of `AttachmentFileProtectionTests` proves the
file is wrapped (the envelope's transport key does not open it, the row's per-file key does), that the file and its
directory are excluded from backup, and that the store applied `.complete` through the real
`FileManager.setAttributes` (the spy calls it first and rethrows its error). It does NOT prove the file system reports
`NSFileProtectionComplete`. Closing that leg needs a receipt from the device run above or from step 8; no code change
can produce it on a simulator.

**Actions**

1. Do steps 1–3 of "MSGR-4.6-IOS — two-device text round trip" (A and B registered, A's conversation with B open),
   preferably with B on a physical iPhone.
2. On A: **Add attachment** → **Photo Library** → pick a photo taken with Location on → **Send**.
3. On the server, list the object store bucket and download the new object (`aws s3 cp s3://<bucket>/<key> obj`).
4. On A: **Add attachment** → **Photo Library** → pick a photo → turn **View once** on → **Send**.
5. On A: hold **Record voice message**, speak for about 5 s, release.
6. On B: open the conversation. Tap the photo; tap the view-once bubble, look, close the viewer; tap the voice
   message's play button, hold the phone to your ear, then tap the speed chip twice.
7. On B, export the received photo (share → Save to Files) and inspect it: `exiftool photo.jpg` (or `mdls`).
8. On B (a physical device), lock the phone and, from a Mac with the device's container downloaded via Xcode
   (Devices and Simulators → the app → Download Container), check `Application Support/attachments/`.

**Expected observation**

- Step 3: the object is ciphertext — `file obj` says `data`, and it does not open as an image.
- Step 6: the photo shows; the view-once photo opens full-screen once, and after closing the bubble reads
  **View-once photo · opened** (A's bubble reads **View-once photo · sent**) and tapping it again shows nothing; the
  voice row shows the play button, 24 bars filling with progress and **0:05 · 1x** → **1.5x** → **2x**; audio moves
  to the earpiece while the phone is at the ear.
- Step 7: no GPS, no EXIF (no DateTimeOriginal, no camera make or model); the long edge is at most 2048 px.
- Step 8: every file under `attachments/` is ciphertext named by a UUID, excluded from backup
  (`xattr -l` shows `com.apple.metadata:com_apple_backup_excludeItem`), and the view-once photo's file is gone.
- Nothing about the attachments (keys, URLs, file names) appears in the Xcode console or the device log.

## MSGR-4.7-IOS — APNs sandbox wake

The one live-delivery path `swift test` cannot reach: a real APNs content-available push waking a backgrounded app.
`MessageSocketTests` and `DeliveryCoordinatorTests` prove the websocket (acks after commit, 1 s / 2 s / 4 s reconnects,
4409), the pull-path drain, cross-path idempotence and Undecryptable rows on every `swift test`; this is the device
half. It needs a physical iPhone (the simulator cannot receive remote pushes from APNs) and an Apple developer team
whose App ID `com.jonathanecole.msgr` has the Push Notifications capability.

**Actions**

1. Build the `Msgr` scheme (`make xcodeproj`, then Xcode) to a physical iPhone with the Push Notifications entitlement
   (`aps-environment` = `development`, generated from project.yml), with `MSGR_BASE_URL` pointing at a local
   msgr-server the phone can reach, and register the phone as in "MSGR-4.2-IOS — register against a local server".
2. Configure that msgr-server so its APNs log sender is replaced by a real APNs sandbox sender: the team's `.p8` key,
   its key id, the team id, topic `com.jonathanecole.msgr`, and the sandbox host `api.sandbox.push.apple.com`.
   Restart the server and confirm in its log that the phone's `PUT /v1/accounts/push` landed (a token is stored for
   the phone's device).
3. On the phone, allow notifications when asked, then background the app with the Home gesture (do not force-quit
   it) and wait at least 10 s, so the 10 s background grace has closed the websocket.
4. From a second account — a simulator registered against the same server as in step 1 — open a conversation with the
   phone's account and send `wake test`.

**Expected observation**

- Within 10 s of step 4 the phone shows a local notification whose title is the sender's name (or "Unknown" before
  profiles land) and whose text is "New message" — the message body (`wake test`) appears nowhere in it.
- The server log shows one APNs request for the phone carrying only `{"aps":{"content-available":1}}` (no alert, no
  body, no sender).
- Opening the app shows `wake test` in the conversation with the sender, and the sender's outgoing bubble moves on to
  `· Delivered`.
- Nothing of the message body, the push token or an aci appears in the Xcode console or the device log.

**Known limitation — a wake while the phone is locked does nothing (no data lost)**

Every Keychain item is written `WhenUnlockedThisDeviceOnly`, so while the phone is locked the identity key, the
registration and the device credential cannot be read. A push that cold-launches the app on a locked phone resolves no
`DeliveryModel` (`CredentialStore.launchState()` reads `.needsRegistration` on any Keychain read error) and the
delegate returns `.noData`. A push or socket frame reaching a still-running process while locked can decrypt nothing
that needs the identity key: `EnvelopeProcessor` maps that store failure to the transient `.storage`, so the envelope
is neither recorded nor acked and stays on the server. In both cases the next foreground drain after unlock delivers
the message. Step 3 therefore leaves the phone UNLOCKED; whether to change the Keychain accessibility class is a
security-posture decision for a human, not part of this ticket.

## MSGR-4.8-IOS — block screenshots

The capture-side half of Block screenshots that `swift test` cannot reach: the `SecureContainer` secure-text-field
layer host only blanks a real device capture (the simulator's screenshot ignores it). The toggle, its default (on) and
its persistence are pinned by `PrivacySettingsModelTests` and `PreferencesStoreTests`.

**Actions**

1. Build the `Msgr` scheme to a physical iPhone and register it as in "MSGR-4.2-IOS — register against a local
   server", then open a conversation with a second account and exchange a message or two so the chat shows bubbles.
2. Settings → **Privacy** → make sure **Block screenshots** is on (the default).
3. Open the conversation and take a screenshot (side button + volume up).
4. Settings → **Privacy** → turn **Block screenshots** off.
5. Open the same conversation and take another screenshot.
6. Open both screenshots in Photos.

**Expected observation**

- With Block screenshots on (step 3), the saved image is black where the conversation was (header, bubbles and
  composer); nothing of the chat is readable.
- With it off (step 5), the screenshot shows the chat as on screen.
- With it on, starting a screen recording from Control Center while the conversation is open blanks the conversation
  to the shield (background + wordmark) for as long as the recording runs.

## MSGR-4.8-IOS — app-switcher shield

The device half of the shield: `AppSwitcherShieldControllerTests` proves on every `swift test` that the shield is
requested on will-resign-active and dismissed on did-become-active, and the app-hosted `AppSwitcherShieldTests`
(`make uitest`) prove that `MsgrAppDelegate` installs it at launch and that the overlay view really enters and leaves the
window; this checks the snapshot iOS actually keeps.

**Actions**

1. On a physical iPhone (or a simulator) with a registered build, open a conversation that shows message text.
2. Swipe up from the bottom edge and pause to open the app switcher (do not leave the app by any other route).
3. Look at msgr's card, then tap it to return to the app.

**Expected observation**

- msgr's multitasking snapshot shows only the shield — the opaque background with the msgr wordmark — and no chat list,
  conversation or message text. This holds with App lock off as well as on.
- After step 3 the shield is gone and the conversation is back as it was.

## MSGR-11.13-IOS — chat list screenshot blocking

The chat list shows each conversation's latest decrypted body (or draft) as its preview, so `ChatListView` is
registered as the sensitive `.chatList` screen and sits in the same `SecureContainer` as a conversation. As above, only a
real device capture shows the blanking. The app-switcher half needs no step of its own: the shield in "MSGR-4.8-IOS —
app-switcher shield" covers the whole window, chat list included.

**Actions**

1. On the physical iPhone from "MSGR-4.8-IOS — block screenshots" (a chat with at least one message), open the
   **Chats** tab with **Block screenshots** on (the default) and take a screenshot.
2. Settings → **Privacy** → turn **Block screenshots** off, return to **Chats** and take another screenshot.
3. Turn **Block screenshots** back on, start a screen recording from Control Center and open **Chats** while it runs.
4. Open both screenshots and the recording in Photos.

**Expected observation**

- With Block screenshots on (step 1), the saved image is black where the list was (title, search, chips, rows and the
  New message button); no name or preview is readable. The tab bar is outside the list and stays visible.
- With it off (step 2), the screenshot shows the list as on screen.
- In the recording (step 3) the list is replaced by the shield (background + wordmark) for as long as it runs.
- Search, the folder chips, the New message and New folder sheets and opening a row work as before in every step.

## MSGR-4.8-IOS — PIN never persisted

The registration-lock PIN is sent once (`PUT /v1/accounts/registration-lock {"pin":…}`, pinned by
`MsgrClientRegistrationLockTests` and `RegistrationLockRowTests`) and must never be written anywhere on the device;
only the server's On/Off answer is stored.

**Actions**

1. Register a simulator against a local msgr-server as in "MSGR-4.2-IOS — register against a local server".
2. Settings → **Privacy** → **Registration lock PIN** → enter `123456` in both fields → **Set PIN**. Wait until the
   row reads **On**.
3. Quit the app from the app switcher and launch it again; open Settings → **Privacy** and check the row still reads
   **On**.
4. Find the app's sandbox: `xcrun simctl get_app_container booted com.jonathanecole.msgr data`, then run
   `grep -r "123456" "<that path>"`.

**Expected observation**

- Step 2's row reads **On**, and still does after the relaunch in step 3.
- Step 4 finds nothing (`grep` prints no match and exits 1). The database is SQLCipher ciphertext, and the
  `preferences` table holds only the On/Off flag, never the PIN.
- Nothing of the PIN appears in the Xcode console or the device log.

## MSGR-2.7-IOS — safety numbers

`SafetyNumberTests` pins the fingerprint vector, `SafetyNumberChangeTests` re-registers a peer with two in-process
identities, and `SafetyNumberQRCodeTests` round-trips the QR code through `CIDetector`; the camera scan and the
two-device flow need real devices (a simulator has no camera).

**Actions**

1. On two iPhones (A and B, both DEBUG builds against the same msgr-server) do "MSGR-4.6-IOS — two-device text round
   trip" so A and B have exchanged a message.
2. On both, open the conversation and tap the avatar / name in the header → **Verify safety number**. Compare the 12
   digit groups on the two screens.
3. On A, tap **Scan code**; allow camera access; point it at B's QR code.
4. On A, tap **Scan code** again and point it at any other QR code (for example a URL).
5. On A, turn **Mark as verified** on, go back to the conversation and to the chat list.
6. Delete and re-install the app on B and register B's number again (a new identity key). From B, send A a message.
7. On A, open the conversation, type a reply and look at the composer; tap **Accept new safety number**, then send.
8. On A, in the iOS Settings app → Privacy & Security → Camera, turn msgr off; then open Verify safety number →
   **Scan code**.

**Expected observation**

- Step 2: both devices show the same 60 digits in the same order, in a monospaced face.
- Step 3: the scanner closes on the first code and A shows "Safety numbers match…"; **Mark as verified** is still off.
- Step 4: A shows "Safety numbers don't match…"; the verified flag is unchanged.
- Step 5: the accent check appears next to B's name in the conversation header and on B's chat-list row.
- Step 6/7: A's conversation shows "Your safety number with <B> has changed"; the check is gone from the header and
  the row; the composer shows the change and **Accept new safety number** instead of Send, and the draft is kept.
  After Accept the message sends; the check does NOT come back until B is verified again.
- Step 8: the scanner shows "Allow camera access in Settings to scan a safety number." and Cancel closes it — no crash.
- Nothing of the digits, the QR payload or a camera frame appears in the Xcode console or the device log.

## MSGR-4.9-IOS — username lookup to message request

Proves username reserve / confirm and the New message lookup against a real msgr-server (MSGR-2.1-SERVER's
`/v1/accounts/username` routes). The lookup sends only the lowercase hex SHA-256 of the canonical name
(`GET /v1/accounts/username/<hash>`, pinned by `UsernameManagerTests`), never the name itself.

**Actions**

1. Do steps 1–7 of "MSGR-4.2-IOS — register against a local server" on two simulators, **A** and **B** (for example
   `xcrun simctl boot "iPhone 15"` and `xcrun simctl boot "iPhone 15 Pro"`), both against the same live local server,
   each registered with its own test number.
2. On **A**: Settings → **Privacy** → **Username**. Type a nickname (for example `rowan`) in **Your username**, press
   Return, check the field shows the nickname followed by the assigned `.NN`, then tap **Confirm username**. Note the
   full `nickname.NN` the screen and the Privacy screen's Username row now show.
3. On **B**: **Chats** → **New message** → type A's `nickname.NN` → **Find**.
4. On **B**: **New message** again → type an unregistered name such as `nobody.99` → **Find**.
5. Read the server's request log for steps 3 and 4, the Xcode console and the device logs of both simulators.

**Expected observation**

- Step 3: the lookup resolves and a conversation with A opens on B (a new "Unknown" row appears in B's chat list).
- Step 4: the sheet stays open and shows **No one has that username** beneath the field.
- The server log shows `GET /v1/accounts/username/<64 lowercase hex characters>` for each lookup and never the typed
  name; nothing typed (the nickname or the looked-up username) appears in the Xcode console or either device log.

## MSGR-5.3-IOS — disappearing message across devices

Live check of disappearing messages between two devices on a real msgr-server. `TimerUpdateTests` (the canonical
`timerUpdate` document, the system rows, send-time and read-time countdowns over two in-process identities),
`MessageStoreTimerTests` (deletion of the row, its attachment file and its quotes; the backup flag) and
`ExpiryJobTests` (the timer armed to the nearest expiry, the foreground sweep, the launch purge) prove the same path on
every `swift test`; this is the live version.

**Actions**

1. Do steps 1–7 of "MSGR-4.2-IOS — register against a local server" on two simulators, **A** and **B** (for example
   `xcrun simctl boot "iPhone 15"` and `xcrun simctl boot "iPhone 15 Pro"`), both against the same live local server,
   each registered with its own test number, and wait until **Finishing setup…** disappears on both.
2. On A, open the conversation with B (step 3 of "MSGR-4.6-IOS — two-device text round trip"), tap the header's
   **Disappearing messages** (timer) button and pick **30 seconds**; tap Back.
3. On A, type `this will vanish` and tap **Send**. Note the time.
4. On B, open the conversation with A and keep it on screen (the app active) so the message is read. Note the time.
5. Watch both devices for 30 seconds after step 4 without leaving the conversation; then go back to each chat list.

**Expected observation**

- After step 2, A shows the system row "You set disappearing messages to 30 seconds" and the header subtitle
  "Disappears after 30 seconds"; once B receives the change, B shows "<A's name, or Unknown> set disappearing messages
  to 30 seconds" and the same subtitle — both devices show the timer-change system row.
- The message disappears on both devices within 30 s of B reading it (step 4): on A it was counting down since the
  send (step 3), so it is gone no later than on B; on B it stays until it is read, then vanishes 30 s later.
- Both chat lists then preview the previous surviving message (or the timer-change row), never `this will vanish`.
- Nothing of the message body appears in the Xcode console, either device log or the server log.

## MSGR-6.3-IOS — invite link with approval

Live check of joining a group through an invite link that needs an admin's approval, on a real msgr-server.
`GroupMessagingTests` (sender-key distribution before the one fan-out batch, identical content per device, both members
decrypting; the opaque `stateCiphertext`; the key rotation after a removal), `GroupManagerTests` (the bounded 409 retry,
invite links, a pending join) and `GroupInfoUITests` (the artboard screen) prove the same path on every run; this is the
live version.

**Actions**

1. Do steps 1–7 of "MSGR-4.2-IOS — register against a local server" on two simulators, **A** and **B** (for example
   `xcrun simctl boot "iPhone 15"` and `xcrun simctl boot "iPhone 15 Pro"`), both against the same live local server,
   each registered with its own test number, and wait until **Finishing setup…** disappears on both. Build both with
   `MSGR_APPLINKS_HOST` set to the server's host; for a local server without an `apple-app-site-association` file, use
   `applinks:<host>?mode=developer` and turn on Settings › Developer › Associated Domains Development.
2. On **A**: **Chats** → **New message** → under **New group** type `Tenants Union`, leave **Admin approval** on and tap
   **Create group**. In the group conversation tap the header, then **Invite link** → **Copy**.
3. On **B**: open the copied link (`xcrun simctl openurl <B's udid> "<the link>"`, or paste it into Notes and tap it).
4. On **A**: go back to the conversation, tap the header again (Group info reloads) and look for B.
5. On **A**: tap **Approve** next to B.
6. On **A**: send `welcome` in the group. Read both simulators' Xcode consoles and the server's request log.

**Expected observation**

- After step 3, B shows the banner **Waiting for an admin to approve**; B's chat list shows no readable group yet.
- After step 4, A's Group info shows B under **Requests** with **Approve** and **Reject**, and the member line still
  counts only A.
- After step 5, B moves to **Members**, A's conversation shows "You approved <B's name, or Unknown>", and B receives the
  group key (B's chat list gains the group conversation).
- After step 6, B receives A's next message, `welcome`, in the group conversation (with A's name above the bubble).
- The server log shows `POST /v1/groups`, `POST /v1/groups/<id>/invite-link`, `POST /v1/groups/join/<linkId>`,
  `PATCH /v1/groups/<id>` and `PUT /v1/groups/<id>/messages` — never the group name, B's name or `welcome`; nothing of
  them appears in either Xcode console.
