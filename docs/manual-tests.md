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

## MSGR-5.15-IOS — two-device animated GIF round trip

Optional live check, same setup as "MSGR-5.5-IOS — two-device photo, voice and view-once round trip".
`AttachmentGIFSendTests` (ciphertext-only upload, `image/gif` only inside the envelope), `GIFSanitizerTests`,
`GIFFrameDecoderTests`, `ConversationGIFRenderingTests` (the animated kind, the malformed-bytes file fallback) and
`AttachmentExpiryTests` (the GIF's ciphertext removed at timer expiry) prove the logic in-process on every
`swift test`. What they cannot show — and what this check is for — is the looping playback on a real screen and the
type Photos hands over for an animated GIF.

**Actions**

1. Do steps 1–3 of "MSGR-4.6-IOS — two-device text round trip" (A and B registered, A's conversation with B open).
2. On A: **Add attachment** → **Photo Library** → pick an animated GIF → **Send**. Repeat with **File** → a `.gif`
   from Files.
3. On the server, download the new objects (`aws s3 cp s3://<bucket>/<key> obj`) and run `head -c 6 obj | xxd`.
4. Watch the message arrive on B; turn on Settings → Accessibility → Motion → Reduce Motion and look again.
5. Send B a file named `broken.gif` whose bytes are `GIF89a` followed by garbage.

**Expected**

- Step 3: the object does not start with `GIF87a` / `GIF89a`, and no request to the relay names `image/gif`.
- Step 4: the GIF plays inline on both devices, looping as the original does; with Reduce Motion on, only its first
  frame shows. A tap opens the image viewer.
- Step 5: the send path refuses bytes that do not decode as a GIF ("Message not sent"); a received undecodable GIF
  (e.g. from another client) shows the file row with its name and size, and the conversation stays usable.

## MSGR-5.13-IOS — two-device link-preview round trip

Optional live check against a local msgr-server with the attachment routes and an object store, plus a public https
page with `og:title`, `og:description` and `og:image`. `MessageSenderLinkPreviewTests`, `LinkPreviewFetcherTests`,
`LinkPreviewContentTests`, `LinkPreviewStorageTests` and `LinkPreviewWiringTests` prove the same path in-process on
every `swift test`; `ConversationLinkPreviewUITests` covers the simulator UI (generate, send, restart, tap).

**Actions**

1. Do steps 1–3 of "MSGR-4.6-IOS — two-device text round trip" (A and B registered, A's conversation with B open).
   On B run a proxy (e.g. Charles, or `tcpdump` on the Mac's bridge) that logs every host B's phone contacts.
2. On A type a message containing the page's https link. Wait for the card to appear on its own (MSGR-5.20-IOS: no
   Generate preview action); tap **Send**. Typing a link slowly and pausing before finishing it (e.g. after
   `https://news.ex`) contacts no host: only a finished link (followed by a space or text, or pasted) is fetched.
3. On A type another link, tap **Remove link preview** as soon as the card (or its loading bar) shows, keep typing
   without changing the link — no card comes back — then **Send**.
4. On A: Settings → Privacy → turn **Generate link previews** off; type a link and wait: no card or loading bar
   appears.
5. On B open the conversation; force-quit and relaunch msgr; open it again. Tap the card.
6. Set the conversation's timer to 30 seconds, repeat step 2, read it on B and wait for it to disappear; then
   download B's container (Xcode → Devices and Simulators) and list `Application Support/attachments/`.

**Expected observation**

- Step 2: the card shows hostname, title, optional description and thumbnail on both phones; the server log shows only
  `POST /attachments/upload-url`, the object PUT and `PUT /messages` from A — never the linked site's host, which only
  A's phone contacted, and only after the tap.
- Step 3: the text arrives on B without a card; A's proxy shows the fetch cancelled.
- Step 4: no request to the linked site leaves A at all.
- Step 5: B's proxy shows no request to the linked site or the image host — only the relay's download-url / object
  GET; the card survives the relaunch; the tap opens the linked page in Safari, the message text unchanged.
- Step 6: after expiry the message, its card and its thumbnail's sealed file are gone from both phones.
- Nothing of the URL, the title or the body appears in the Xcode console or the device log.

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

- Within 10 s of step 4 the phone shows a local notification whose title is the sender's name (their decrypted
  profile name since MSGR-2.9-IOS, else the username the conversation was started with, else "Unknown") and whose text
  is "New message" — the message body (`wake test`) appears nowhere in it. (Since MSGR-4.10-IOS this holds with
  Settings → Notifications → **Show message text** OFF; with it on — the default — and App lock off, the text is the
  decrypted `wake test`; see "MSGR-4.10-IOS — notification preview".)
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
- Step 5: the blue verified seal appears next to B's name in the conversation header and contact profile, and on
  the bottom-trailing corner of B's avatar in Chats. VoiceOver includes "verified" once in the chat row's label.
- Step 6/7: A's conversation shows "Your safety number with <B> has changed" and removes the seal from the header
  and chat avatar. The composer keeps the draft and shows **Accept new safety number**. After accepting the change,
  the message sends and the seal stays absent until B is verified again.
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

- Step 3: the lookup resolves and a conversation with A opens on B (a new row titled with A's `nickname.NN` appears in
  B's chat list — since MSGR-2.9-IOS the looked-up username is the local fallback name; it read "Unknown" before).
- Step 4: the sheet stays open and shows **No one has that username** beneath the field.
- The server log shows `GET /v1/accounts/username/<64 lowercase hex characters>` for each lookup and never the typed
  name; nothing typed (the nickname or the looked-up username) appears in the Xcode console or either device log.

## MSGR-2.9-IOS — notification diagnosis

The ticket reported two symptoms on build 8: no permission prompt, and no visible notifications. They were reported,
not reproduced; this is what the code shows, each finding with the test that pins it.

1. **Fresh install, registration in-session.** `ShellView`'s registration completion builds the `DeliveryModel` and
   calls `foreground()` at once, and the first `foreground()` of a process registers for APNs and asks for permission.
   So a fresh install IS asked, right after registration. Not a code defect; no fix. Since MSGR-2.9-IOS that first
   ask happens only while the status is `.notDetermined` (`NotificationPermissionTests.testAFreshInstallIsAskedExactlyOnce`).
2. **Upgraded build-8 account.** Its choice was already made on build 8, so `requestAuthorization` shows nothing by
   design: iOS never asks twice. A user who denied (or dismissed) on build 8 has no path back except the Settings app.
   Fix: the user-invoked **Settings → Notifications** screen reports the real status, offers the prompt only while it is
   available and **Open Settings** otherwise (`NotificationSetupModelTests`); the launch path never re-requests a decided
   choice (`NotificationPermissionTests.testAnUpgradedAccountsDecidedChoiceIsNeverReRequested`).
3. **One transient token upload failure.** Build 8 sent `PUT /accounts/push` once per launch with no retry
   (`Task { try? await client.setPushToken }`), so a single network blip left the server with no token — and no
   pushes — until the next cold launch. Fix: a bounded retry (1 s, 2 s, 4 s, 8 s; five tries) and a re-send on every
   foreground until the server confirms the token (`PushTokenRetryTests`, red against the build-8 code: one request,
   no retry).
4. **Not code:** Focus modes, notification summaries, the APNs environment (a TestFlight build talks to PRODUCTION
   APNs, so the server must use `api.push.apple.com` with a production-capable key), iOS throttling of
   content-available pushes, and the locked-phone Keychain limit (below). The device records below separate these.

## MSGR-2.9-IOS — profiles, discovery and notification readiness

The later build-12 two-phone results are recorded in [the attended proof](msgr20-attended-proof.md).
It distinguishes the successful unlocked normal-send notification/tap test from the interrupted
reinstall trial and the known locked-phone limitation; older observations below remain historical.

`swift test` proves the profile key migration (`MsgrMigrationV9Tests`), the cipher and content vectors
(`ProfileCipherVectorTests`, `ContentDocumentVectorTests`; the shared cross-repo copy is
`contracts/schemas/profile-cipher-v1.json`), text / acknowledgement / attachment compatibility with a profile key
(`ProfileKeyCompatibilityTests`), the two-identity encrypted key share, fetch, failed fetch,
retry and rename through `DeliveryCoordinator` (`ProfileLifecycleTests`), discovery's three requests for 2,500 numbers
(`DiscoveryManagerTests`), `byNumber: false` (`ProfileRoutesTests`, `PrivacySettingsModelTests`), the notification
title wait (`DeliveryModelProfileTitleTests`) and the token retry (`PushTokenRetryTests`). `make uitest` proves the
Notifications screen against the REAL system prompt (`NotificationSetupUITests`) and Find contacts' permission paths
(`FindContactsUITests`). What only devices can show is below. **Every result field without device evidence reads
`UNVERIFIED`.** Record no secret: no token, number, aci, PIN or key.

### Upgrade from build 8 (relaunch twice)

1. Install TestFlight build 8, register, exchange messages with a second account so a direct conversation exists.
2. Install this build over it (do not delete the app). Launch, background, force-quit, launch again.

- Result — `PASS` on 2026-10-14 UTC: iPhone 17 Pro, iOS 26.7.1, TestFlight 8 → 10 without reinstall.
  Existing direct chats and historical previews remained; registration survived two force-quit/cold relaunches.
- Result — `PASS`: saved `MSGR Test 17`, observed the successful-save confirmation, and verified the name
  after each of two cold relaunches. Exact key cardinality is covered by `MsgrMigrationV9Tests`, not device inspection.

### Historical build-10 procedure — two devices resolve each other's names

1. On A: Settings → **Profile** → name `Alice Liddell` → **Save** (reads "Saved. People you message can see it.").
2. On A: send any text to B in the existing conversation (texts carry A's profile key).
3. On B: watch the chat row, the conversation header and its initials; background B and have A send again.

- Result — B's chat row, header and initials read `Alice Liddell` without a relaunch: `UNVERIFIED`
- Result — B's banner title reads `Alice Liddell`, body `New message`: `UNVERIFIED`
- Result — the server log shows `PUT /v1/profile` with only `nameCiphertext` / `aboutCiphertext` (and `avatarKey`): `UNVERIFIED`

### Historical build-10 trial — TestFlight + production APNs

Preconditions: a TestFlight build (production `aps-environment`), the server's APNs sender on `api.push.apple.com`,
permission granted (Settings → Notifications reads **On**).

1. On B, background msgr (Home gesture — NOT force-quit) and wait at least 30 s (well past the 10 s socket grace).
2. From A, send `wake test`.
3. Wait up to 60 s, then tap the banner.

| Field | Result |
| --- | --- |
| Device model and iOS version | iPhone 17 Pro, iOS 26.7.1 (23H30) |
| Build number | TestFlight 0.1.0 (10), commit `f1bb02c`; independently verified by CoreDevice |
| Authorization state shown by Settings → Notifications | On, observed in app; user confirmed iOS Allow Notifications and Banners enabled |
| APNs gateway environment (production) | TestFlight production signing; gateway configured per release baseline, direct live gateway check `UNVERIFIED` |
| Seconds backgrounded before the send | `UNVERIFIED` |
| Visible banner appeared (yes / no) | `UNVERIFIED` |
| Banner title is the resolved name, body is `New message` | `UNVERIFIED` |
| Tapping opened the existing conversation, `wake test` shown exactly once | `UNVERIFIED` |

A provider (APNs) `200` response is NOT proof: it means Apple accepted the push, not that a banner was shown. Only
the "Visible banner appeared" row counts.

### Historical build-10 trial — locked, terminated and force-quit

| State | How to reach it | Expected | Result |
| --- | --- | --- | --- |
| Locked (app suspended) | background msgr, lock the phone, send from A | No banner until unlock is possible: the Keychain is `WhenUnlockedThisDeviceOnly`, so nothing that needs the identity key can be decrypted while locked; the envelope stays queued and arrives on the next unlocked foreground | `UNVERIFIED` |
| Terminated by the system | background msgr, open many heavy apps until it is evicted, send from A | iOS may relaunch msgr in the background for the content-available push; a banner appears only if the phone is unlocked and iOS did not throttle the push | `UNVERIFIED` |
| Force-quit by the user | swipe msgr away in the app switcher, send from A | No banner: iOS does not deliver content-available pushes to a force-quit app until the user opens it again | `UNVERIFIED` |

**Remaining delivery limitations (not changed by this ticket):** the Keychain class stays `WhenUnlockedThisDeviceOnly`
(KeychainItem tests still pin it) so a locked cold launch cannot open the database key; content-available pushes are
throttled by iOS and never guaranteed; a force-quit app receives none. Showing banners in these states needs a
**follow-up dependency** — a Notification Service Extension with a visible-alert payload from msgr-server (a server
payload change plus a security-model review of what the extension may read) — which is deliberately not implemented
here.

### Find contacts and "Who can find me by number"

1. On B: Chats → New message → **Find contacts** → read the explanation → **Continue** → allow (or choose limited
   access and share only A).
2. On A: Settings → Privacy → **Who can find me by number** → **Nobody**; then on B repeat step 1.

- Result — the Contacts prompt appeared only after Continue, never at launch: `UNVERIFIED`
- Result — B found A while A was Everyone, and not after A chose Nobody: `UNVERIFIED`
- Result — the server log shows `PUT /v1/accounts/discoverability {"byNumber":false}` and discovery requests carrying
  only `hashes`: `UNVERIFIED`
- Result — with Contacts denied, Find contacts offers **Open Settings** and messaging by username still works:
  `UNVERIFIED`

The server-side guarantee that an opted-out account is never matched is MSGR-2.3-SERVER's tested acceptance
criterion (`src/discovery/routes.test.ts`); iOS proves only that it sends `byNumber: false` and keeps re-sending an
unsynced choice.


### MSGR-20 attended recovery: notification tap routing

The previous implementation posted no routing metadata and installed no notification response delegate.
The notification now carries only the random local message UUID in `msgr.local-message-id`; its body stays
`New message`. The default tap is retained until the registered, unlocked tabs resolve that message in the
encrypted store and replace the Chats navigation path with its existing conversation. Missing messages do
not create conversations; cancellation on app lock retains the request, and sign-out clears it.

`LocalMessageNotifierTests.testProductionNotificationCarriesOnlyLocalRouteAndGenericBody` failed against
the old empty metadata payload before the routing field was restored. `NotificationRouteTests` covers
read-only resolution, duplicate envelope rejection, missing messages, locked storage and cancellation.
These automated checks do not establish TestFlight/APNs delivery. The historical build-10 device-result table above was unverified in that attempt. Build 10 was installed and
the upgrade/profile checks above passed. The later build-12 result is recorded in
[the attended proof](msgr20-attended-proof.md). The first attended send produced no user-observed notification, and the test message
was absent after foregrounding; Mirroring disconnected during that send. Sender/destination and delivery
must be established before attributing this result to APNs. No passing background-notification result is claimed for that interrupted build-10 trial.

### Build 10 device crash during attended verification

At 2026-10-14 07:00:43 UTC, the iPhone 17 Pro produced a build-10 crash report: `EXC_BREAKPOINT` / `SIGTRAP`,
on `com.apple.NSURLSession-delegate`, in `CheckedContinuation.resume(throwing:)` / `_assertionFailure`.
The app frames were not symbolicated. The WebSocket ping bridge was the unguarded throwing continuation
callback; replaying duplicate failure callbacks against that bridge reproduced the same continuation-misuse
trap (`swift test --filter WebSocketTransportPingTests`, unexpected signal 5).

The bridge now atomically consumes its continuation before resuming it. Duplicate failures, a successful pong
followed by cancellation, and concurrent callbacks pass; existing unanswered/answered ping lifecycle tests pass.
This is a regression fix supported by the crash signature and replay, not proof of successful device delivery.
The corrected build-12 candidate subsequently passed the physical delivery check recorded in
[the attended proof](msgr20-attended-proof.md).

## MSGR-2.15-IOS — profile picture shared and changed across two devices

The driven two-client proof of AC1 (A's picture shows in B's chat list AND conversation header) and AC2 (A's changed
picture shows on B after B's next fetch), against a local msgr-server with the MSGR-1.13-SERVER profile routes
(`GET /v1/profile/{aci}` answering the opaque `updatedAt` token). No unit or fixture result substitutes for it:
`ProfileAvatarUITests` proves only the seeded rendering (AC3 and its inverse), and `ProfileRefresherAvatarTests` /
`PeerProfileAvatarTests` prove fetch → store → snapshot over stubs and a real encrypted temp database.

**Driven run:** `bash scripts/profile-avatar-evidence.sh` performs steps 2–6 end to end against a local relay: a
throwaway Postgres, msgr-server from its own checkout (compiled into `.build/`, migrations applied, the log
verification sender) and a TLS S3-compatible object store that verifies every SigV4 presigned signature and refuses an
`Authorization` header. It verifies two registration sessions and runs `LiveProfileAvatarTwoClientTests`, whose two
clients are composed like the app (`AppEnvironment`, `ProfileHub`, `LiveProfileEditor`, `LiveConversationMessaging`,
`makeDeliveryParts`, `makeChatList`, `makeConversation`); B's chat row and conversation header are rendered by their
own SwiftUI views and checked pixel by pixel (P1 pure green, P2 pure magenta). Its result, screenshots and object-store
request counts land in `docs/evidence/msgr-2-15-ios/two-client/` (README.md carries the status of the last run). The
simulator procedure below remains the by-hand version.

**Actions**

1. Do steps 1–7 of "MSGR-4.2-IOS — register against a local server" on two simulators (A and B) and wait until
   **Finishing setup…** disappears on both.
2. On A: Settings → Profile → set a name and pick photo P1 (a distinct, recognisable image) → **Save**. In the server
   log: `POST /v1/profile/avatar/upload-url`, the object `PUT`, then `PUT /v1/profile` with an `avatarKey`.
3. On A: open a conversation with B (as in "MSGR-4.6-IOS — two-device text round trip") and send `hello` (the text
   carries A's profile key).
4. On B: wait for `hello`, then foreground the app (the drain's refresh fetches A's profile). Open Chats, then the
   conversation with A. Capture a screenshot of each.
5. On A: Settings → Profile → pick photo P2 (visibly different from P1) → **Save**.
6. On B: background and foreground the app (or reopen the conversation after the stale window), so B's next fetch
   runs. Capture the chat list and the header again.

**Expected observation**

- After step 4, B's row for A and B's conversation header both draw P1: the row is one VoiceOver stop whose label
  ends ", profile picture" (its tile is hidden from VoiceOver), and the header tile is `conversation-avatar-image`
  (VoiceOver: "<name>, profile picture"), never the `conversation-avatar-initials` placeholder.
- After step 6 both surfaces draw P2, not P1; B's server log shows a second avatar object `GET` only for the changed
  profile (an unchanged `updatedAt` costs no download).
- The server log and the device log show no avatar bytes, no decrypted name and no presigned avatar URL.

Record each step as PASS or UNVERIFIED with its screenshot under `docs/evidence/msgr-2-15-ios/two-client/`; a step not
actually observed stays UNVERIFIED.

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

## MSGR-4.10-IOS — notification preview

Live check of "Show message text": the notification body is the locally decrypted text while the setting is on and the
app lock does not require authentication, and "New message" otherwise. `DeliveryModelPreviewTests` (the production
`DeliveryModel.newText` path over a real encrypted database: on, off, locked, past the 30 s grace, a background launch
with App lock on, an unreadable store, a blank text), `LocalMessageNotifierTests` (the whole content surface),
`PreferencesStoreTests` / `MsgrMigrationMessagePreviewsTests` (persistence, v12) and `NotificationSetupModelTests` (the
switch) prove the same on every `swift test`; this is the device half.

**Actions**

1. Set up the phone and the second account exactly as steps 1–2 of "MSGR-4.7-IOS — APNs sandbox wake" (a physical
   iPhone with the Push Notifications entitlement, the APNs sandbox sender on the server, a simulator as the sender).
2. On the phone: **Settings** → **Notifications**; confirm **Show message text** is on (the default) and App lock is off
   (**Settings** → **Privacy**). Background the app with the Home gesture, wait at least 10 s, and from the simulator
   send `preview on`.
3. On the phone: open the app, **Settings** → **Notifications** → turn **Show message text** off; force-quit the app,
   relaunch it and check the switch still reads off. Background it, wait 10 s, and send `preview off`.
4. On the phone: turn **Show message text** back on, then **Settings** → **Privacy** → turn **App lock** on. Return to
   Home normally, wait at least 31 s (past the 30 s unlock grace), and send `locked wake`.
5. Tap each notification.

**Expected observation**

- Step 2: the banner's title is the sender's name (as before) and its text is `preview on`.
- Step 3: the switch survives the relaunch; the banner's text is "New message" — `preview off` appears nowhere in it.
- Step 4: the banner's text is "New message" — `locked wake` appears nowhere — although the setting is on.
- Step 5: each tap opens the sender's conversation exactly as before this change (after App lock's authentication in
  step 4).
- The server log shows only `{"aps":{"content-available":1}}` pushes (no alert, no body, no sender); nothing of any
  message text appears in the Xcode console, the device log or the server log.

Step 4 exercises a locked background app. User force-quit suppresses background remote-notification launches until
the app is relaunched ([Apple's remote notification guide](https://developer.apple.com/library/archive/documentation/NetworkingInternet/Conceptual/RemoteNotificationsPG/HandlingRemoteNotifications.html)).
The cold-launch preview policy is covered separately by `DeliveryModelPreviewTests` with no live app-lock controller.

## MSGR-4.20-IOS — notification preview over an alert push

The relay now registers alert-capable APNs tokens (`alertNotifications: true`), so a new message arrives as an alert
push carrying `msgr.remote-alert` and a generic "New message" alert. Before MSGR-4.20-IOS the drain of such a push
posted no local banner at all, so "Show message text" never showed the text. Since MSGR-4.24-IOS the drain posts every
stored message's banner — the decrypted text while a preview is allowed, else "New message"; the wake's first banner
plays the push's one sound — as that message's ONE notification: the Notification Service Extension completes the same
push silently (no alert, no sound) when it finds the
message already stored by the app (docs/notification-extension.md, "One push, two drains, one notification"). (Before
MSGR-4.24-IOS the banner joined the relay's generic alert, which showed TWO notifications for one message.)
`RemoteAlertDeliveryTests` (the production
`handlePush(presentedRemotely: true)` → drain → `newText` path over real sealed envelopes: on, off, toggled between two
pushes on the same model, App lock on) prove the decision on every `swift test`, and `RemoteAlertLockedDeviceTests`
covers the locked phone below; this is the device half and is not executed by the delivery lane.

**Actions**

1. Set up the phone and the second account as steps 1–2 of "MSGR-4.7-IOS — APNs sandbox wake", with the server's
   alert-push sender enabled (the phone's token registered with `alertNotifications: true`).
2. On the phone: confirm **Settings** → **Notifications** → **Show message text** is on and App lock is off. Background
   the app, wait at least 10 s, and send `alert preview on`.
3. Lock the phone with the side button (the app process stays alive), wait 10 s, and send `alert preview locked`.
   Unlock and open the app.
4. Turn **Show message text** off (no relaunch), background it, wait 10 s, and send `alert preview off`.

**Expected observation**

- Steps 2 and 3: exactly ONE notification per message, titled with the sender's name, whose text is the message
  (`alert preview on` / `alert preview locked` on the lock screen) — no second generic "New message" alert beside it
  (MSGR-4.24-IOS); one sound per message.
- Step 4: exactly one notification reading "New message"; `alert preview off` appears nowhere.

**Locked phone, executed on every `swift test`** (`RemoteAlertLockedDeviceTests`, a Keychain double that refuses every
read and write with `errSecInteractionNotAllowed`, as `WhenUnlockedThisDeviceOnly` does while locked):

- App process running, session with the sender already set up (step 3): the alert drain decrypts from the open
  database (`completeUntilFirstUserAuthentication`) and the stored session WITHOUT reading the Keychain, posts the text
  banner — with the push's one sound — and acks the envelope (the extension then finds nothing new and shows nothing,
  MSGR-4.24-IOS).
- First message from a peer while locked (building the session needs the identity key from the Keychain): the drain
  fails CLOSED — no local banner, the generic alert stands, nothing acked, no Undecryptable row — and the first drain
  after unlock posts the text and acks it.

**Generic by design — app process not running while locked.** A cold background launch on a locked phone cannot read
the Keychain, so `DeliveryHub.resolve()` builds no model and only the relay's generic alert shows (`MsgrAppDelegate`).
The owner decided on 2026-11-01 that this case stays generic (the board's decision record for MSGR-4.20-IOS):
showing text there would need a Notification Service Extension with a shared keychain / App Group and a weaker
Keychain class — a security-posture change with its own security review, not part of this bug fix. MSGR-4.21-IOS is
that change (below; docs/notification-extension.md records the security tradeoff).

## MSGR-4.21-IOS — locked-device preview

The Notification Service Extension (`NotificationService.appex`, MsgrNotificationService's `NotificationServiceCore`)
receives the relay's mutable alert push (`msgr.remote-alert`, MSGR-1.16-SERVER), drains the mailbox through the app's own
`DeliveryCoordinator` into the App Group's shared database, and rewrites the alert before iOS shows it — so the text
shows even with the app swiped away and the phone locked after its first unlock. On every `swift test`, through the
production `didReceive(_:withContentHandler:)` over real sealed envelopes: `NotificationServiceCoreTests` (text + title,
newest text, the tap's metadata and route, no duplicate app banner), `ExtensionPreviewGateTests` (previews off, App lock
on, unreadable settings: "New message", the text nowhere) and `ExtensionFailurePathTests` (expiry, no key, no
registration, no container, database busy, network error, undecryptable envelope, a call left to the app: the original
alert unchanged; since MSGR-4.24-IOS a drain that completes with nothing new — a typing-only push, or envelopes the
app already stored — completes silently instead). The migration of an existing install is `SharedContainerMigrationTests` +
`KeychainAccessibilityMigrationTests` (and the app-hosted `KeychainAttributeTests` on the real Keychain). The tap itself
is driven in the simulator by `NotificationTapUITests`: the extension's rewritten metadata, built by the same
`MessageNotificationContent` builder, handed to the app delegate's own tap handler from a cold launch and from a
suspended app, with and without the app lock — it opens that message's conversation (after Unlock when locked). A
simulator cannot receive the APNs push or show the system banner, so this section is the device half; the delivery lane
does not execute it.

**Preconditions**

- A TestFlight build of this change installed over the previous build (so the upgrade migration runs), opened once and
  unlocked, notification permission granted, "Show message text" on, App lock off.
- The server's alert-push sender enabled with `mutable-content: 1` (MSGR-1.16-SERVER), the phone's token registered with
  `alertNotifications: true`, and a second registered account (another phone, or the simulator) that has an accepted
  conversation with the phone.

**Actions**

1. Open the app on the phone once after installing the build; check every existing conversation and photo still opens
   (the database, attachments and Keychain items moved to the App Group / new class).
2. Swipe the app away in the app switcher. Lock the phone with the side button and leave it locked (after the first
   unlock since boot).
3. From the second account send `nse locked preview`.
4. Without unlocking, look at the lock screen. Then tap the notification, unlock, and observe which screen opens.
5. Swipe the app away again, turn the phone's App lock ON in msgr first (then swipe away and lock), and send
   `nse locked hidden`.
6. Turn App lock off and **Show message text** off, swipe away, lock, and send `nse previews off`; tap it after unlock.
7. Open the app and look at the conversation and the chat list.

**Expected observation**

- Step 3/4: one notification titled with the sender's name whose text is `nse locked preview` on the locked screen
  (one sound); the tap opens that conversation directly after unlock — from a cold launch.
- Step 5 and 6: one notification titled with the sender's conversation name whose body reads "New message" (App lock
  hides the text, not who sent it — docs/notification-extension.md); `nse locked hidden` / `nse previews off` appear
  nowhere in it; the tap still opens that conversation (after unlock, behind the app lock in step 5).
- Step 7: each of the three messages shows exactly once, with no second banner posted by the app for any of them.

**Evidence:** UNVERIFIED — no physical-device run was possible from the delivery lane (it has no iPhone, TestFlight
build, APNs or second account). Record here the TestFlight build number, the date, the iOS version and the observed
result of steps 1–7 once the device run is done; until then this criterion stays pending.

## MSGR-4.24-IOS — one message, one notification

Reported 2026-11-04 on two iPhones (main at cbbb118e, ad-hoc build 0.45.0): one incoming text showed TWO
notifications — the relay's generic msgr / "New message" alert and the app's text banner. The relay's alert push
carries `mutable-content` AND `content-available`, so the same push runs the Notification Service Extension and wakes
the app; whichever stored the envelope second used to show its own notification too. Now the extension completes
SILENTLY (no alert, no sound) when its drain completes with nothing new, and the app's alert-drain banner is posted
whether or not a preview is allowed — the wake's first banner with the push's one sound — and also for an Undecryptable /
Unsupported row the app stored first ("New message"). On every `swift test`: `SingleNotificationRaceTests` (both
orderings of the race, previews on / off, App lock on, an Undecryptable envelope the app stored first, through
`didReceive` and `handlePush(presentedRemotely:)` over the same store and relay stub),
`NotificationServiceCoreTests` (nothing new → empty content), `ExtensionFailurePathTests` (every failure and expiry
still delivers the original), `RemoteAlertDeliveryTests` (one banner per alert-drained message, only the first
sounding) and
`DeliveryCoordinatorCompletionTests` (the drain's completed / unannounced signal). This section is the device half; the
delivery lane does not execute it.

**Preconditions**

- Two iPhones running a build of this change; the recipient opened it once, notification permission granted, "Show
  message text" on, App lock off; the server's alert-push sender enabled (`mutable-content` + `content-available`), the
  recipient's token registered with `alertNotifications: true`; an accepted conversation between the two accounts.

**Actions**

1. Reproduce the report's setup: background the recipient's app (do NOT swipe it away) and wait more than 10 s so its
   socket closes. From the other phone send `one notification A`.
2. Repeat step 1 three more times (`one notification B` … `D`) — the race between the extension and the app's wake goes
   either way, so several sends exercise both orderings.
3. Swipe the recipient's app away (only the extension runs now) and send `one notification E`.
4. Turn **Show message text** off; background the app, wait more than 10 s, send `one notification F`.
5. Turn it back on and App lock ON; background the app, wait more than 10 s, send `one notification G`.
6. Turn App lock off; put the recipient in airplane mode for the send of `one notification H` from the other phone,
   then turn airplane mode off with the app still backgrounded.
7. Tap each notification in turn (unlocking as needed) and note which screen opens.

**Expected observation**

- Steps 1–3: for each message exactly ONE notification, titled with the sender's conversation name, whose body is the
  message text; one sound (never none). The build has no Notification Filtering entitlement yet
  (docs/notification-extension.md): if a step shows the generic msgr alert beside the text, or an empty banner, record
  it here — that is the entitlement gap, not a pass.
- Steps 4 and 5: exactly one notification each, body "New message"; `one notification F` / `G` appear nowhere in it.
- Step 6: at least one notification for `one notification H` (the original generic alert when the extension's drain
  fails, or the text); never none.
- Step 7: a text / "New message" notification opens that message's conversation; a generic msgr alert opens Chats.

**Evidence:** UNVERIFIED — no physical-device run was possible from the delivery lane (no iPhones, ad-hoc build or
APNs). Record here the build, the date, the iOS version and the observed result of steps 1–7; until then the device half
of AC1 stays pending. Superseded in part by MSGR-4.27-IOS below: the app no longer banners an alert push.

## MSGR-4.27-IOS — single toggle-honoring notification

Reported after MSGR-4.24-IOS: one incoming message, app not in the foreground, still showed TWO notifications — first a
toggle-IGNORING one (the push's own presentation: the relay's generic alert, or the extension's empty content, which iOS
does not suppress without the Notification Filtering entitlement), then the app's toggle-honoring banner. Now an alert
push's app drain posts NO banner, and when the app stored the message first the extension rewrites the push for it
(newest unannounced incoming row, same `NotificationPreviewGate`), so the push's presentation IS the one honoring
notification. The one remaining path that would have handed back an empty content for a real message — the app had
already bannered it from a backgrounded socket or a silent wake — no longer does: the extension removes that app banner
(`AppBannerReplacing`, the notification center's local, non-push banners routed to the message) and presents the same
message in its place through the same gate, without a second sound (`ExtensionOutcome.replaceAppBanner`). An empty
content is now handed back only when NO notification for the message is on screen (receipts / typing, a dismissed
banner), so no outcome depends on iOS suppressing it. On every `swift test`: `SingleNotificationRaceTests` (both
orderings, toggle on / off, a burst announced once per message across successive pushes, App lock, an Undecryptable row
the app stored first, an app-bannered message replaced, never
repeated), `AppBannerReplacementTests` (the replacement with the toggle off, read banners replaced with either toggle
state, dismissed banners left alone, only
local routed banners touched, the production environment wired to the notification center, stop / storage failure during
the banner lookup preserving the original-alert fallback, and privacy changes during banner removal hiding text while
preserving the message route), `RemoteAlertDeliveryTests` (no
banner on an alert drain; a silent wake's banner kept, toggle-honoring and marked), `RemoteAlertLockedDeviceTests`,
`MessageStoreUnannouncedTests`, `NotificationServiceCoreTests` and `ExtensionFailurePathTests` (every failure still the
original alert). `ExtensionPreviewGateTests` covers unreadable settings on the app-stored rewrite path and privacy
changes while that rewrite waits for notification ownership;
`NotificationServiceSoundTests` pins that path's named sound. `RemoteAlertDeliveryTests` also holds a callback's preview
lookup while an alert drain starts, so it cannot add a banner after its lookup completes.
`NotificationPostingFailureTests` rejects an app banner and verifies that the extension can still rewrite its push
with either toggle state, and that a rejected post cannot consume the same wake's only banner for a conversation.
`NotificationAnnouncementContentionTests` exercises a pending app post beyond the extension's former 3 s announcement
timeout (both toggles) and a silent wake waiting beyond its former 5 s announcement timeout, counting the surviving
notifications after both processes finish. This section is the device half; the delivery lane does not execute it, and
it has not yet been run on a device.

**Preconditions:** as MSGR-4.24-IOS above (two iPhones, this build, alert pushes on, an accepted conversation).

**Actions**

1. "Show message text" ON, App lock off. Background the recipient's app (do NOT swipe it away), wait more than 10 s,
   send `single A` from the other phone. Repeat for `single B` and `single C`.
2. Turn "Show message text" OFF; background, wait more than 10 s, send `single D`, then `single E`.
3. Swipe the app away; send `single F` (toggle still off), then turn the toggle on, swipe away again, send `single G`.
4. Legacy / nothing dropped: with the server's alert sender disabled (silent pushes only), background the app and send
   `single H`.
5. Put the recipient in airplane mode, send `single I`, turn airplane mode off with the app backgrounded.
6. Socket first: open the recipient's app, background it and within 5 s (its socket still up) send `single J`, toggle
   on; repeat with the toggle off for `single K`.

**Expected observation**

- Steps 1 and 3 (`G`): exactly ONE notification per message, titled with the conversation, body = the message text;
  never a generic msgr / "New message" or blank banner before it.
- Steps 2 and 3 (`F`): exactly ONE notification per message, the conversation title with body "New message"; the text
  appears nowhere; no second notification.
- Step 4: exactly one notification (the app's own banner), honoring the toggle.
- Step 5: at least one notification for `single I`; never none, never two for the same message.
- Step 6: exactly ONE notification per message left in Notification Center (`J` with its text, `K` "New message"); if
  the relay also pushed, the app's banner is replaced by the push's, never joined by a blank or generic one.

**Evidence:** UNVERIFIED — the delivery lane has no physical iPhone, ad-hoc build or APNs relay. Record the build, date,
iOS version and the observed result of steps 1–6 here; until then the AC's device clause stays pending.

## MSGR-4.25-IOS — notification tap

**Status: PENDING.** The device re-run on both phones has not been done; it waits for a build carrying this fix. The
simulator proofs below do not stand in for it.

Before the fix, tapping a message notification on a backgrounded app crashed the app instead of opening the
conversation. The tap callback was declared `nonisolated async`, so Swift returned it — and called UIKit's completion
handler — on a cooperative thread. UIKit runs its state-restoration snapshot inside that completion, asserts it is on
the main thread, and aborts. Since the fix, `MsgrAppDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:)`
— declared once on the UIKit-free `NotificationTapDelegate`, which `MsgrAppDelegate` subclasses — forwards to
`NotificationTapResponder.respond`, which calls the completion on the main thread after handing the tap to
`NotificationRoute.shared` (`application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` now completes on the
main thread too). The fix is proven by `NotificationTapResponderTests` on every `swift test`, whose
`testTheDelegateCallbackInvokedOffTheMainThreadCompletesOnTheMainThreadAfterRoutingTheTap` invokes that inherited
production callback through the `UNUserNotificationCenterDelegate` requirement from a background queue (completion on
the main thread, the tap routed first), and by `NotificationTapBannerUITests` in the simulator, which taps a real
SpringBoard banner. Its four cases are the extension-rewritten message alert and the app's own `LocalMessageNotifier`
banner (each opens the conversation), the relay's generic alert (Chats opens) and App lock on (the lock screen first,
the conversation after Unlock).

**Red on the pre-fix callback.** The delegate test calls the callback through the protocol's Objective-C selector, so
it compiles unchanged against the pre-fix `nonisolated func userNotificationCenter(_:didReceive:) async`. On
2026-11-05, with `NotificationTapDelegate`'s method temporarily put back to that pre-fix body (parse, then
`await MainActor.run { NotificationRoute.shared.receive(tap) }`), `swift test --filter
NotificationTapResponderTests/testTheDelegateCallbackInvokedOffTheMainThreadCompletesOnTheMainThreadAfterRoutingTheTap`
failed with exit code 1 and two failures. The first was `XCTAssertEqual failed: ("Optional(false)") is not equal to
("Optional(true)") - the delegate's completion handler ran off the main thread`. The second was `("nil") is not equal
to ("Optional(true)") - the tap was not routed before the completion ran`, because the completion never reached the
main thread. With the fix restored, all six `NotificationTapResponderTests` pass.

**Simulator run (2026-11-06).** On the iPhone 17 simulator (iOS 26.2), from the build-for-testing products of this
change, `xcodebuild test-without-building -xctestrun
.build/DerivedData/Build/Products/Msgr_iphonesimulator27.2-arm64.xctestrun -only-testing:MsgrUITests/NotificationTapBannerUITests`
passed all four cases (exit 0): `testTappingAMessageBannerOpensThatConversationWithoutCrashing`,
`testTappingTheAppsOwnBannerOpensThatConversationWithoutCrashing`, `testTappingTheGenericAlertOpensChatsWithoutCrashing`
and `testTappingAMessageBannerWhileLockedShowsTheLockThenTheConversation`. The generic-alert and the locked cases also
passed on their own, each in a separate `-only-testing:MsgrUITests/NotificationTapBannerUITests/<case>` run. This is the
simulator half only; the device half below is still pending.

**Recorded crash evidence (before the fix)**

- Devices: two iPhones on iOS 27.2, ad-hoc build 0.45.0 of `main` at `cbbb118e`, 2026-11-04 18:55 and 19:43 PST.
- Crash reports: `Msgr-2026-11-04-185549.ips`, `Msgr-2026-11-04-194309.ips` and `Msgr-2026-11-04-194420.ips` are the
  aborts: `EXC_CRASH (SIGABRT)`, `abort() called`. The SIGKILL reports between them are the relaunches.
- Symbolicated against the dSYM with UUID `44DD7432` (it matches the installed build). The faulting thread is
  `com.apple.root.user-initiated-qos.cooperative`. Its frames are `completeTaskWithClosure` → `@objc closure #1 in
  MsgrAppDelegate.userNotificationCenter(_:didReceive:)` → `-[UIApplication
  _updateSnapshotAndStateRestorationWithAction:windowScene:]` → `-[UIApplication
  _updateStateRestorationArchiveForBackgroundEvent:…]` → `-[UIApplication _performBlockAfterCATransactionCommitSynchronizes:]`
  → `NSAssertionHandler handleFailureInMethod` → `objc_exception_throw` → `abort`.

**Actions** (on each of the two phones, with a build that carries this fix)

1. Install the build, open it once, grant notification permission and leave App lock off.
2. Background the app (go to the Home screen). From a second account, send a message. Tap the banner the app posts.
3. Background the app again, lock the phone, send another message, and tap the alert the Notification Service
   Extension rewrote (it shows the conversation title).
4. Background the app and send a message the extension cannot rewrite, so the relay's generic "New message" alert
   shows (for example, right after a reboot, before the first unlock). Tap it after unlocking.
5. Turn App lock on, background the app past the 30 s grace period, send a message and tap its notification.

**Expected observation**

- Steps 2–5: the app never aborts, and no new `Msgr-*.ips` crash report appears in Settings → Privacy & Security →
  Analytics Data.
- Steps 2 and 3: the app opens directly on the conversation the message belongs to, showing that message.
- Step 4: the app opens on Chats.
- Step 5: the lock screen shows first, and after a successful unlock the conversation opens.

**Evidence:** PENDING. Record here, for each phone, the build number, the date, the iOS version and the observed result
of steps 1–5 once the fixed build is installed. Until then this criterion stays pending.

## MSGR-7.3-IOS — link via the desktop-link mock

Live check of Link new device against a real msgr-server (MSGR-7.1-SERVER), with `scripts/provisioning-peer.sh`
playing the new desktop device of the device-linking contract (docs/provisioning.md). (The ticket names the script
`Scripts/provisioning-peer.sh`; it lives in the repo's existing lowercase `scripts/` directory, since a second
`Scripts/` would collide with it on case-insensitive filesystems.) `ProvisioningEnvelopeTests` (the contract vector and
the link-code → provisioning flow), `LinkingQRPayloadTests` and `LinkedDevicesModelTests` prove the same path on every
`swift test`; this is the live version. The phone must be a REAL iPhone (the simulator has no camera) on the same
network as the server.

**Actions**

1. Start a local msgr-server and register the phone against it: steps 1–7 of "MSGR-4.2-IOS — register against a
   local server", with `MSGR_BASE_URL` pointing at an address the phone can reach. Wait until **Finishing setup…**
   disappears.
2. On the Mac, run `MSGR_SERVER=http://127.0.0.1:8080 DEVICE_NAME="Desktop mock" bash scripts/provisioning-peer.sh`
   (use the server's URL). It prints a QR code and the `msgr://link?address=…&key=…` text, then waits.
3. On the phone: Settings → **Privacy**. Note the **Linked devices** row reads **1 of 5**. Tap it; the Linked devices
   screen opens with no rows and **Link new device** enabled.
4. Tap **Link new device** (allow camera access when asked) and scan the QR code in the terminal.
5. Watch the terminal and the phone for up to 60 s.
6. Back on the phone, go back to **Privacy**; then swipe the **Desktop mock** row on Linked devices left, tap
   **Unlink** and confirm.
7. Scan any other QR code (for example a URL) with **Link new device**.

**Expected observation**

- Step 2: the script prints the QR code and the `msgr://link` line.
- Step 5: the script prints `Decrypted: linkCode=<43 characters> aci=<the phone's aci> (identity key pair: N bytes)`
  — it never prints the key pair itself — then `PUT /v1/devices/link -> 200 {"aci":…,"deviceId":2}`. Within a few
  seconds the phone shows **Linked: Desktop mock** under the header, a **Desktop mock** row (Linked <today>, Last active
  …) and **2 of 5**; Privacy's row reads **Linked devices 2 of 5**.
- While the scanner is up, a screenshot or screen recording shows the shield, not the camera (Block screenshots on).
- Step 6: the row disappears only after the confirmation; the count returns to **1 of 5**; the server log shows
  `DELETE /v1/devices/2`.
- Step 7: the screen shows **That's not a msgr linking code** and the server log shows no `POST /v1/devices/link-code`.
- If the script is stopped before the scan (no socket waits at the address), the phone shows **Could not link that
  device. Try again.**; if the envelope arrived but the new device never calls `PUT /v1/devices/link`, the phone shows
  **The other device didn't finish linking** after 60 s.
- Nothing of the link code, the identity key or the provisioning address appears in the Xcode console or the device
  log.

## MSGR-5.9-IOS — the in-app image viewer

On-device check of the full-screen image viewer. `ConversationModelImageViewerTests` (open, retry, close, Delete for
me, expiry, the view-once refusals), `ImageViewerTests` (the zoom geometry), `LocalConversationAttachmentAccessTests`
(`imageData` never reads a view-once photo) and the `ConversationAttachmentUITests` photo test (thumbnail → zoom →
pan → reset → Close → same position, on the `-msgr-ui-test-chats conversation-attachments` launch) plus its app-lock
test (photo open → background → the real lock replaces it, `-msgr-ui-test-app-lock relock`) prove the same paths on
every run; this adds what a simulator cannot: a real pinch, Face ID, the real 30 s grace and a live expiry. Use two
registered devices (A, B) with a 1:1 chat.

The automated download-retry proof is separate from retrying a local decrypt. Run
`swift test --filter 'AttachmentReceiveTests|ImageDownloadRetryWiringTests|ConversationModelImageViewerTests'`.
A transient encrypted transport failure leaves an ordinary incoming photo pending; its **Try again** action obtains
a fresh download URL and ciphertext through the real model, live messaging implementation and downloader, then
observes the stored photo thumbnail. The tests retain active-claim exclusion, post-claim state and protected-data
checks, permanent-failure key erasure, and the view-once and outgoing-file refusals. A deliberately disconnected live
retry witness makes the fresh-URL and ciphertext assertions fail. An undecodable local photo is covered separately
by the unavailable-viewer UI test.

**Actions**

1. On A, send B a photo (not view-once) and a view-once photo. On B, open the chat and wait for both to download.
2. On B, tap the photo's thumbnail. Pinch out, drag the photo, double tap, double tap again. Tap **Close**.
3. Turn on **Privacy → Block screenshots**; open the photo again and take a screenshot.
4. Turn on **Privacy → App lock**. Open the photo, send the app to the background for more than 30 s, return.
5. Set the chat's disappearing-message timer to 30 seconds on A and send another photo. On B, open it and leave the
   viewer up until the timer runs out.
6. On B, open the view-once photo, close it, then tap its "View-once photo · opened" bubble.
7. On B, long-press the photo bubble and swipe it right.

**Expected observation**

- Step 2: the photo opens inside msgr (no Photos app, no share sheet), zooms with the pinch up to 4x, pans only while
  zoomed and never off screen, double tap zooms to 2.5x and back to fit; Close (and VoiceOver's "Close") returns to the
  chat at the same scroll position, the photo bubble where it was.
- Step 3: the screenshot is black while the viewer is up.
- Step 4: the lock screen shows instead of the photo; after unlocking, the chat is back and the viewer is closed.
- Step 5: when the message expires the viewer closes by itself and the bubble is gone.
- Step 6: no viewer opens.
- Step 7: the long-press menu opens and swipe-to-quote works as on any bubble.
- No network request is made to open, zoom or close the photo; nothing about it appears in the device log.

## MSGR-21.2-IOS — message send and receive motion

On-device look at the entrance (design/msgr/MessageMotion.dc.html). The timing is pinned by `MessageMotionTests`
(keyframes, durations, curves, Reduce Motion), which rows animate by `MessageEntrancePlanTests` and
`ConversationModelMotionTests` (including the 500 ms motion-clock bound and typing-before-receive sequence), and the
growth re-pin by `ConversationScrollGrowthTests`. `ConversationMessageMotionUITests` covers send and receive at the
bottom and in history, typing-receive and Reduce Motion using bounded waits for state and stable visible frames;
XCUITest action and snapshot latency do not measure animation duration. The entrance modifier adds no accessibility
hint or announcement; label/value assertions alone cannot prove that. This procedure adds what those tests cannot
judge — how the motion reads. Use two registered devices (A, B) with a 1:1 chat open on A at its newest message.

**Status:** not yet observed on a device; the expected results below have not been recorded.

**Actions**

1. On A, type a message and tap Send.
2. On B, send A a message; then on B start typing, wait for "… is typing" on A, and send.
3. Put A in flight mode, send three messages from B, then take A out of flight mode so they are delivered together.
4. On A, scroll up into history; on B, send a message. Then on A send one.
5. Close and reopen the chat on A; scroll up and down.
6. Turn on **Settings → Accessibility → Motion → Reduce Motion** and repeat steps 1–2.

**Expected observation**

- Step 1: the composer empties at once; the bubble lifts out of the composer field in the field's colours and
  radius, turns into the accent bubble on the way and settles with a slight overshoot; the older rows glide up as the
  row opens, nothing jumps.
- Step 2: the incoming bubble rises from below and fades in, settling with a small spring; with the typing row up,
  the typing row fades out upward first and the bubble follows it.
- Step 3: the bubbles arrive one after another in order, not all at once.
- Step 4: the received message does not move the list (the "1 new message" pill shows); the sent one scrolls the
  list to it and appears at rest — no entrance, because it arrived while the list was not at its newest message.
- Step 5: nothing animates.
- Step 6: each new bubble only fades in briefly, without moving, scaling, changing colour or growing; VoiceOver reads
  each row as before, with no motion hint.

## MSGR-8.3-IOS — relayed voice call

Live check of a foreground 1:1 voice call against a real msgr-server with coturn (MSGR-8.1-SERVER: envelope type
`call` and `GET /calling/turn`). `CallRoundTripTests`, `CallCoordinatorTests`, `TurnCredentialCacheTests` and
`CallWiringTests` prove the signaling, relay policy, TURN cache, busy / stale / hangup rules and the shell wiring on
every `swift test`, and `CallScreenUITests` the screen over the scripted fixture; only this procedure exercises real
WebRTC media through a real relay. **Status: documented, not yet executed** — no observation below has been recorded
on a device; record the date, devices, build and what was actually seen when it is run. MSGR-8.5-IOS extends this
procedure for CallKit and must keep it.

The automated foreground proof separates screen observations from media actions: `CallScreenUITests` exercises the
conversation button, mute controls, End and selected-pair status; `CallWiringTests` drives the real presentation,
scoped controls and coordinator and records `[true, false, true]` audio-enabled calls plus exactly one peer close.
`CallLifecycleRaceTests` suspends configuration, peer creation and SDP negotiation across hangup, while
`CallMuteOrderingTests` checks delayed completions cannot overwrite newer intent. `CallShutdownTests` covers account
teardown and retired stack removal; `CallAudioSessionOwnershipTests` checks shared audio ownership. The teardown and
audio-ownership changes were identified from source review, without a reproduced physical-device failure. Run the
targeted host proof with `swift test --filter 'Call|TurnCredentialCache'`; the full native build and UI proof remains
`make gate`. Neither command establishes live audio through coturn; that remains the unexecuted procedure below.

**Actions**

1. Start the local msgr-server stack with coturn (`deploy/compose.yml`, `TURN_*` set) on a host both phones can reach,
   and register two REAL iPhones (A and B) against it — steps 1–7 of "MSGR-4.2-IOS — register against a local server" —
   with `MSGR_BASE_URL` pointing at that host. Put the phones on DIFFERENT networks (for example one on cellular).
2. On both: exchange one text so the conversation is accepted on both sides (not a message request).
3. On both: Settings → **Privacy** → turn **Always relay calls** on.
4. On A: open the conversation with B and tap **Voice call** (allow microphone access when asked). On B: the call
   screen rings as **Incoming voice call**; tap **Accept**.
5. Talk for at least 30 s; on A tap **Mute microphone**, speak, then tap it again.
6. On B tap **End**.
7. Turn **Always relay calls** off on both, repeat steps 4–6, and compare the status line.

**Expected observation**

- Step 4: A's screen shows B's conversation name, the lock and **Encrypted** until a candidate pair is selected, then
  **Encrypted · relayed**; the state line counts the duration once connected. The coturn log shows allocations from
  BOTH phones; the server log shows only `call` envelopes (ciphertext) and `GET /v1/calling/turn` — no SDP, no
  `a=fingerprint`, no candidate text.
- With Always relay calls on, a debug build's `RTCPeerConnection.statistics` shows the selected candidate pair's local
  candidate type `relay` on both phones; no `host` or `srflx` candidate of either phone appears in the other's
  received candidates.
- Step 5: B stops hearing A while A's Mute is on, and hears A again after the second tap.
- Step 6: both screens close within a few seconds and audio stops on both phones.
- Step 7: with the preference off the line may read **Encrypted · direct** (it follows the selected pair, never the
  preference).
- A screenshot or screen recording of either call screen shows black / the shield (Block screenshots on).
- Nothing of an SDP, an ICE candidate or the TURN password appears in the Xcode console or the device log.

## MSGR-8.4-IOS — relayed video call

Live check of a foreground 1:1 VIDEO call over the same encrypted signaling and coturn relay as the voice call above.
`CallRoundTripTests` (the encrypted offer / answer / ICE carry `video: true` through two real Signal sessions),
`CallVideoTests` (camera access asked in context, the video seam driven only for video calls, a denied camera that is
never reported active, Flip, End releasing the capture session and no duplicate on the next call),
`CallVideoOrderingTests` (the latest camera intent wins across suspensions), `CallShutdownTests`, `CallWiringTests`,
`CallModelTests` and `CallScreenRenderTests` (including the `.call` sensitive-screen registration of the video layout)
run on every `swift test`; `CallScreenUITests` drives the video screen over the scripted fixture
(`-msgr-ui-test-call relay|direct`, `-msgr-ui-test-camera granted|denied`). A simulator has no camera, so none of them
sees a real frame; only this procedure exercises the real camera, H.264 and the RTCMTLVideoView renderers through a
real relay. **Status: documented, not yet executed** — no observation below has been recorded on a device; record the
date, devices, build and what was actually seen when it is run. MSGR-8.5-IOS extends this procedure for CallKit and
must keep it.

**Actions**

1. Prepare two REAL iPhones (A and B) exactly as in steps 1–3 of "MSGR-8.3-IOS — relayed voice call" (local server with
   coturn, different networks, accepted conversation, **Always relay calls** on). On A, reset the camera permission
   (Settings → General → Transfer or Reset iPhone → Reset → Reset Location & Privacy) so the prompt appears again.
2. On A: open the conversation with B and tap **Video call**. Allow camera access when the system asks (microphone too).
   On B: the call screen rings as **Incoming video call**; tap **Accept** and allow camera access.
3. Leave the call up for at least 30 s; on A drag the small self-view to the opposite corner.
4. On A tap **Turn camera off**, wait 5 s, then **Turn camera on**. Then tap **Flip camera** twice.
5. On A tap **Mute microphone**, speak, then tap it again.
6. On B tap **End**. Immediately place a second video call from A and End it again.
7. On B: Settings → msgr → Camera off. From A place a video call; on B tap **Accept**.

**Expected observation**

- Step 2: the camera prompt appears on A only after the Video call tap (never at launch), and on B only after Accept.
  Both screens show the peer's name, **Encrypted · relayed** once a pair is selected, the peer's live video in the
  large tile and this phone's own camera in the small self-view (outlined while the camera is on). The server log shows
  only `call` envelopes and `GET /v1/calling/turn`; coturn shows allocations from both phones.
- In a debug build, `RTCPeerConnection.statistics` on both phones shows an outbound `video` RTP stream whose codec is
  `video/H264` next to the `audio/opus` one, and the selected candidate pair's local candidate type `relay`.
- Step 3: the self-view follows the finger and stays inside the remote tile.
- Step 4: B's large tile stops receiving A's video while A's camera is off — the renderer keeps no live picture (the
  call schema has no "remote camera off" signal, so B may see a held last frame or an empty tile; record which) — and
  A's self tile reads **Camera off**; video resumes after the second tap. Each Flip switches A's preview and B's view between the front and back cameras.
- Step 5: B stops hearing A while muted; the video continues.
- Step 6: both screens close; the camera indicator (green dot) on A goes out within a couple of seconds of each End,
  and the second call shows exactly one preview — never a frozen frame from the first call.
- Step 7: B's call connects with audio both ways; B's self tile reads **Camera off**, the camera button's VoiceOver
  value reads **Camera access denied**, tapping it never turns the camera on, and nothing crashes. A still hears B; A's
  large tile shows no live video from B.
- A screenshot or screen recording of either call screen shows black / the shield (Block screenshots on).
- Nothing of an SDP, an ICE candidate or the TURN password appears in the Xcode console or the device log.

## MSGR-8.5-IOS — relayed CallKit call

Live check of CallKit ringing and PushKit wake for the relayed calls above: the content-free VoIP push (MSGR-8.1-SERVER's
`apns-voip` platform on `PUT /accounts/push`), the immediate CallKit report, the pull of the encrypted offer, and the
system call UI on a locked or backgrounded phone. `VoIPPushRoutingTests` drives the real delegate-to-pull signal on
every `swift test` (the PushKit delegate's call into `CallKitBridge.receiveVoIPPush` → `DeliveryModel.handlePush` →
`GET /messages` → `EnvelopeProcessor` decrypting a real two-identity `call` offer → the one `CallCoordinator`, with
61 s / 60 s offers off a pinned clock and distinct pull-failure and undecryptable-offer cases); `VoIPPushDelegateTests`
drives the production links in front of and behind it — `VoIPPushRouter` (every decision of the PushKit delegate,
which `VoIPPushCoordinator` only forwards to: report before `completion`, the unavailable fallback, the token),
`CallKitBridgeSlot` (`CallKitHub`'s reporter and launch-state gates, rebuild after teardown, the async subscription)
and the bridge's production pull through `DeliveryHub`; `CallKitBridgeTests`
and `CallKitActionTests` pin dedupe, reconcile, callId scoping, provider reset and the `didActivate` audio gate;
`VoIPTokenRegistrationTests` and `PushTokenWireTests` the token route. A simulator receives no VoIP push and CallKit's
lock-screen UI is not drivable there, so only this procedure exercises PushKit, CallKit and the audio session on real
devices. **Status: documented, not yet executed** — no observation below has been recorded on a device; record the
date, devices, build and what was actually seen when it is run. It extends — and keeps — the two procedures above.

Known limit to record, not to work around: the device credential is a WhenUnlockedThisDeviceOnly Keychain item, so a
VoIP push that COLD-launches a locked phone cannot read it; the app still reports the push to CallKit (PushKit requires
it) and ends that call at once as failed. A phone where msgr is still running in the background holds the credential
and rings normally.

**Actions**

1. Prepare two REAL iPhones (A and B) exactly as in steps 1–3 of "MSGR-8.3-IOS — relayed voice call" (local msgr-server
   with coturn and the server's VoIP push credentials for the `com.jonathanecole.msgr.voip` topic, different networks,
   accepted conversation, **Always relay calls** on). Launch msgr on both once while unlocked so each registers its
   APNs and VoIP tokens.
2. On B: background msgr (home screen), then lock the phone. On A: tap **Voice call**.
3. On B: answer from the lock screen with the CallKit slider. Talk for at least 30 s; on B use the CallKit **mute**
   button, speak, then unmute; on A tap **Mute microphone** once and back.
4. On A tap **End**. Repeat steps 2–3 and end from B's CallKit **End** button instead.
5. Repeat step 2 with a **Video call** from A; on B answer, open msgr from the CallKit UI, and toggle **Turn camera
   off** / **on**; End on either side.
6. On B: decline a call from the lock screen. Then with B's network off, call from A, wait more than 60 s, turn B's
   network back on.

**Expected observation**

- Step 1: the server log shows `PUT /v1/accounts/push` twice per phone, one with `"platform":"apns-voip"`; neither
  token appears in the Xcode console or the device log.
- Step 2: B rings on the lock screen within a few seconds, first as **Incoming call** (the push is content-free), then
  with A's conversation name ("Unknown" without one) once the offer is pulled and decrypted — never a number or an aci.
  The server log shows only `call` envelopes, `GET /v1/messages` and `GET /v1/calling/turn` — no SDP, no
  `a=fingerprint`, no candidate text. Exactly one call appears in CallKit even if the push is delivered twice.
- Step 3: audio flows both ways only after Accept (CallKit activates the audio session; nothing is heard while it
  rings). In a debug build `RTCPeerConnection.statistics` on both phones shows the selected candidate pair's local
  candidate type `relay`; coturn shows allocations from both phones. B's CallKit mute silences B for A and the in-app
  mute button follows it; A's in-app mute shows on A's CallKit UI.
- Step 4: End on either side removes the call from both system UIs within a few seconds and audio stops.
- Step 5: video starts after the camera prompt (in context), the camera toggles reach the peer, End stops capture.
- Step 6: Decline ends the call on A as declined. The late offer never rings on B: B shows the CallKit call briefly
  (the push came before its age was known), then ends it unanswered; msgr's history (MSGR-8.6-IOS) gets one missed call.
- Calls never appear in the iOS Phone app's Recents (`includesCallsInRecents` is off).
- A screenshot or screen recording of the in-app call screen shows black / the shield (Block screenshots on).
- Nothing of a push token, an SDP, an ICE candidate or the TURN password appears in the Xcode console or the device
  log.

**Recorded evidence** (fill in every field when the procedure is run; a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / tester | |
| Build (version, build number, debug or release) | |
| Phone A (model, iOS version, network) | |
| Phone B (model, iOS version, network) | |
| msgr-server commit / coturn version | |
| Step 1: `apns-voip` `PUT /v1/accounts/push` seen per phone (yes / no, log excerpt without the token) | |
| Step 2: B lock-screen ring, first "Incoming call" then the conversation name (yes / no, seconds to ring) | |
| Step 2: server log shows no SDP / `a=fingerprint` / candidate text (yes / no) | |
| Step 3, phone A: selected candidate pair — local candidate type, remote candidate type (from `RTCPeerConnection.statistics`) | |
| Step 3, phone B: selected candidate pair — local candidate type, remote candidate type | |
| Step 3: any `host` / `srflx` candidate of one phone seen in the other's statistics (yes / no) | |
| Step 3: coturn allocations from both phones (yes / no, allocation log lines with addresses redacted) | |
| Step 3: audio only after Accept; CallKit mute ↔ in-app mute mirrored (yes / no) | |
| Step 4: End from A and from B's CallKit removes both system UIs (yes / no) | |
| Step 5: video after the in-context camera prompt; toggles reach the peer (yes / no) | |
| Step 6: decline ends A as declined; late offer ends unanswered with one missed call (yes / no) | |
| Not in Recents; call screen shielded in a screenshot (yes / no) | |
| Deviations / notes | |

## MSGR-9.3-IOS — recovery-key setup for secure backups

Live check of secure-backup setup against a real msgr-server (MSGR-9.1-SERVER's `PUT /v1/backups/auth`).
`RecoveryKeyTests`, `BackupKeysVectorTests` and `BackupRequestSignerTests` pin the contract vector of
docs/secure-backups.md; `BackupEnrollerTests` the registration body, the Keychain writes only after a 2xx and the
failure paths; `BackupSetupModelTests` / `BackupSetupPresenterTests` the gating and copy; `BackupSetupWiringTests` the
production wiring; `BackupSetupUITests` the screen over the scripted fixture (`-msgr-ui-test-backups ready|fail`). This
adds what they cannot: the real server, the real Keychain, the real pasteboard, share sheet and print panel.

**Actions**

1. Register a simulator against a local msgr-server as in "MSGR-4.2-IOS — register against a local server".
2. Settings → **Privacy**; the **Secure backups** row reads **Off**. Tap it, read step 1, tap **Continue**.
3. On step 2, take a screenshot. Tap **Copy recovery key**, paste into Notes, wait 70 s and paste again.
4. Tap **Password manager** (the share sheet opens; cancel it) and **Print or write down** (the print panel opens;
   cancel it).
5. Pick the **US$1.99 a month** card, check the acknowledgment, tap **Turn on backups**. Type one wrong group and the
   other three right, tap **Confirm and turn on**; then fix it and confirm again. Tap **Done**.
6. Read the server log and its `backups` table; quit and relaunch the app and open **Privacy** again.
7. Stop the server, start setup again on a second simulator and confirm the four groups.

**Expected observation**

- Step 3: the screenshot is black where the key was (Block screenshots on); the first paste shows the 16 groups, the
  second (after the 60 s expiry) pastes nothing; the key never reaches another device's Universal Clipboard.
- Step 5: the wrong group shows "Those groups don't match your recovery key…" and nothing is sent; the right ones send
  one `PUT /v1/backups/auth` with an `X-Backup-Id` header, a `publicKey` body and NO `Authorization` header (204).
- Step 6: the `backups` row holds the backupId and a 33-byte public key starting `05`; after the relaunch the row reads
  **Pending first backup** — never On and never a date (no backup has been uploaded; MSGR-9.4-IOS owns that).
- Step 7: setup shows "Could not turn on backups…" and Privacy still reads **Off**.
- The recovery key appears nowhere in the Xcode console, the device log, the server log or the app's sandbox
  (`grep -r` for one of its groups over `xcrun simctl get_app_container booted com.jonathanecole.msgr data` finds
  nothing).

## MSGR-17.4-IOS — AC1: TestFlight full gate at the repair commit

**Superseded by MSGR-17.9-IOS:** `testflight.yml` no longer has a `regression` job or runs any UI test, so this
procedure can no longer be run at a later commit; it is kept as the historical record of the repair's obligation. The
nightly's current check is "MSGR-17.9-IOS — unit-only nightly ships to TestFlight" below.

**Status: PENDING.** Nothing below has been observed yet; a procedure, a fixture, a focused run or a local gate does
not establish a live pass. Original obligation, verbatim:

> Given the failure evidence, when gh workflow run testflight.yml runs at the repair commit, then the full suite passes.

Failure evidence: TestFlight run 32, <https://github.com/jonathan132c/msgr-ios/actions/runs/40298473262> (`schedule`,
`main` @ `4caa715b564cb7bc782825a7605adad9f266418f`), failed jobs `regression / simulator` and its aggregator
`regression / build`; incident `27df7693ad19eef53ac46f47`. The one failing test was
`BackupSetupUITests/testARefusedRegistrationLeavesThePrivacyRowOff` (a lost tap on the acknowledgment; the same commit
passed run 40179474526), recorded in `docs/evidence/msgr-17-4-ios/failure.json` and `ac3.json`. Verified locally
before merge (automated, not this step): `BackupSetupUITests` on iPhone 17 (iOS 26.2) with the repaired helper, the
repo gate (whose `scripts/ci/ui-tests.py --mode focused` escalates this diff to the full suite, reason
`unmapped-or-shared:.github/testflight/test_schedule.py`; the runner itself is unchanged from `main`) and
`python3 -m unittest discover -s .github/testflight -p 'test_*.py'` (CI's `release-config` job), and the FULL UI
selection a TestFlight run uses (`scripts/ci/ui-tests.py --mode full -- xcodebuild test-without-building …`, iPhone 17 /
iOS 26.2, local simulator): receipt `mode: full`, `complete: true`, `exitCode: 0`; 16 app-hosted tests and 114 UI tests,
0 failures, 1 skipped (the env-gated `LiveMessagingUITests/testLiveDeviceConversation`, skipped on CI too), recorded in
`docs/evidence/msgr-17-4-ios/ui-full-local.json`. That local run is not this step: it does not establish the live pass.
What only GitHub can show is the full-mode hosted macos-26 / Xcode 26.6 / iPhone 17 (iOS 26.2) simulator job at the
pushed repair commit, the self-hosted archive and the App Store Connect upload.

**Required identity:** the repair commit `<sha>` = the MSGR-17.4-IOS commit as pushed (the PR head, and after merge
the squash commit on `main`); record which one was run. A run at any other SHA does not count.

**Actions**

1. `REPO=jonathan132c/msgr-ios; SHA=<repair commit>; BRANCH=<branch whose head is SHA>`;
   confirm `gh api repos/$REPO/commits/$BRANCH --jq .sha` prints `$SHA`.
2. Dispatch: `gh workflow run testflight.yml --repo $REPO --ref $BRANCH` (no inputs: a new upload, so `regression`
   runs).
3. Find it: `gh run list --repo $REPO --workflow testflight.yml --branch $BRANCH --event workflow_dispatch
   --json databaseId,headSha,status,conclusion,url --limit 5`; take the newest run whose `headSha` is `$SHA` as `RUN`.
4. Wait for it: `gh run watch $RUN --repo $REPO --exit-status` (exit 0 only if it concluded `success`).
5. Jobs: `gh run view $RUN --repo $REPO --json jobs --jq '.jobs[] | [.name, .conclusion] | @tsv'`.
6. Results: `gh run download $RUN --repo $REPO --pattern 'simulator-results' --dir
   docs/evidence/msgr-17-4-ios/testflight-$RUN`, then
   `jq '{mode, head, workflowRun, complete, exitCode}' docs/evidence/msgr-17-4-ios/testflight-$RUN/*/ui-selection.json`
   and `xcrun xcresulttool get test-results summary --path
   docs/evidence/msgr-17-4-ios/testflight-$RUN/simulator-results/simulator.xcresult`.

**Expected observation**

- Step 4 exits 0; step 5 lists `version`, `regression / release-config`, `regression / package`,
  `regression / simulator`, `regression / build`, `upload` and `distribute`, every one `success`.
- Step 6 prints `"mode": "full"`, `"head": "<SHA>"`, `"workflowRun": "<RUN>"`, `"complete": true`, `"exitCode": 0`, and
  the xcresult summary reports `"result": "Passed"` with 0 failed tests.

**Recorded evidence** (stored in `docs/evidence/msgr-17-4-ios/testflight-<RUN>/`; a blank field means not observed,
never passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| Repair commit SHA run (PR head or `main` squash) | |
| TestFlight run URL and id | |
| Job conclusions (version, release-config, package, simulator, build, upload, distribute) | |
| Receipt `mode` / `head` / `workflowRun` / `complete` / `exitCode` | |
| xcresult result / failed-test count | |

## MSGR-17.4-IOS — AC2: full-suite nightly canary at the repair commit

**Superseded (2026-11-27):** CI is unit-only; `ui-regression-nightly.yml` and the gate's `simulator` job were removed
(`.github/testflight/test_ci_unit_only.py`). Kept as history; this canary can no longer be run.

**Status: PENDING.** Nothing below has been observed yet; a procedure, a fixture, a focused run or a local gate does
not establish a live pass. Original obligation, verbatim:

> Given the nightly workflow, when a full-suite canary runs at the repair commit, then all required jobs pass and its
> producer receipt identifies that commit; the default-branch schedule is configured and enabled.

Already proven locally before merge (automated, not this step): `.github/testflight/test_schedule.py` (CI's
`release-config` job) asserts `testflight.yml` carries `schedule: cron '0 9 * * *'` and `workflow_dispatch`, calls the
reusable gate, and that a non-PR run selects `UI_TEST_MODE=full`; it goes red on a copy without the schedule. The
producer receipt is `build/ui-selection.json`, uploaded by the gate's `simulator` job as `ui-regression-receipt-<attempt>`
and written by `scripts/ci/ui-tests.py` with `head` and `workflowRun`. The full UI selection the canary runs passed
locally (`ui-tests.py --mode full`, receipt `complete: true` / `exitCode: 0`, 114 UI + 16 app-hosted tests, 0 failures;
`docs/evidence/msgr-17-4-ios/ui-full-local.json`). Not proven before merge, and pending here: the canary itself — a
hosted full-suite run at the pushed repair commit in which every required job passes and whose receipt names that
commit and run — and the workflow's ENABLED state on GitHub at the time of the canary; the repository can only carry
the schedule's configuration. Observed once before merge (2026-10-29, read-only, not a substitute for step 7):
`gh api repos/jonathan132c/msgr-ios/actions/workflows/testflight.yml --jq .state` printed `active`, recorded in
`docs/evidence/msgr-17-4-ios/workflow-state.json`; step 7 re-observes it at the canary, because a workflow can be
disabled (by hand, or by GitHub after 60 days without repository activity) after that read. What only GitHub can show
is the run itself and the enabled state at that run.

**Required identity:** the repair commit `<sha>` = the MSGR-17.4-IOS commit as pushed (the PR head, and after merge
the squash commit on `main`); record which one was run. A run at any other SHA does not count.

**Actions**

1. `REPO=jonathan132c/msgr-ios; SHA=<repair commit>; BRANCH=<branch whose head is SHA>`;
   confirm `gh api repos/$REPO/commits/$BRANCH --jq .sha` prints `$SHA`.
2. Dispatch the canary: `gh workflow run ui-regression-nightly.yml --repo $REPO --ref $BRANCH` when that workflow
   exists on `$BRANCH` (MSGR-17.1-IOS); otherwise the nightly is `testflight.yml` itself:
   `gh workflow run testflight.yml --repo $REPO --ref $BRANCH`. Record which workflow was dispatched as `WF`.
3. Find it: `gh run list --repo $REPO --workflow $WF --branch $BRANCH --event workflow_dispatch
   --json databaseId,headSha,status,conclusion,url --limit 5`; take the newest run whose `headSha` is `$SHA` as `RUN`.
4. Wait for it: `gh run watch $RUN --repo $REPO --exit-status`.
5. Jobs: `gh run view $RUN --repo $REPO --json jobs --jq '.jobs[] | [.name, .conclusion] | @tsv'`.
6. Receipt: `gh run download $RUN --repo $REPO --pattern 'ui-regression-receipt-*'
   --dir docs/evidence/msgr-17-4-ios/canary-$RUN`, then
   `jq '{mode, head, dirty, workflowRun, complete, exitCode}' docs/evidence/msgr-17-4-ios/canary-$RUN/*/ui-selection.json`.
7. Default-branch schedule: `gh api "repos/$REPO/contents/.github/workflows/$WF?ref=main" --jq .content | base64 -d
   | grep -A2 'schedule:'` and `gh api repos/$REPO/actions/workflows/$WF --jq '{state, path}'`.

**Expected observation**

- Step 4 exits 0; step 5 lists every job of `$WF` (for `testflight.yml`: `version`, the four `regression / …` jobs,
  `upload`, `distribute`) `success`.
- Step 6 prints `"mode": "full"`, `"head": "<SHA>"`, `"workflowRun": "<RUN>"`, `"complete": true`, `"exitCode": 0`
  (record `dirty` as printed).
- Step 7 shows a `cron:` line under `schedule:` on `main` and `"state": "active"`.

**Recorded evidence** (stored in `docs/evidence/msgr-17-4-ios/canary-<RUN>/`; a blank field means not observed, never
passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| Repair commit SHA run (PR head or `main` squash) | |
| Workflow dispatched (`WF`), canary run URL and id | |
| Job conclusions | |
| Receipt `mode` / `head` / `dirty` / `workflowRun` / `complete` / `exitCode` | |
| `main` cron line and workflow `state` | |

## MSGR-8.10-IOS — outgoing voice and video ringback

Status: **pending, not executed**. Player-state tests and the procedure below do not establish audible output or
physical routes. Implementation and automated coverage are described in [call-ringback.md](call-ringback.md).
Existing unexecuted MSGR-8.3/8.4/8.5 observations above remain pending.

Use two physical iPhones running iOS 17+, registered as accepted, unblocked peers, a signed build, a reachable
msgr-server and TURN service. Record the exact build/source identity, device/iOS versions and service versions.

1. Place a voice call from A to B. Leave B unanswered for at least two complete six-second cadences. On A, confirm
   the calling screen and listen for the repeating tone through the receiver. Change system call volume and
   record its effect. Minimize and restore: the tone should continue as one loop with the same call.
2. Answer on B. Exchange a test phrase in both directions. Record whether the tone stopped immediately on answer,
   before live speech, without overlap, and stayed silent throughout the connected call. End the call.
3. Repeat steps 1–2 for video: expect the same cadence through speaker/current route. Repeat with camera access
   denied; progress audio and the audio call should remain usable.
4. Repeat unanswered voice and video calls, separately declining on B, hanging up on A, and ending through CallKit.
   After each dismissal confirm no full-screen call, no minimized banner and no lingering or restarted tone.
5. If a compatible peer can emit `hangup` with `reason: timeout`, exercise it during confirmed playback and record
   it as **remote-timeout cleanup**. Confirm silence and dismissal. This is distinct from an automatic unanswered
   deadline: the iOS coordinator has no such timer. Automatic deadline generation and unattended expiry stay pending.
6. Repeat with available Bluetooth and wired accessories, selecting the external route before/during waiting and
   retaining it through answer. Observe system-volume changes, temporary audio interruption and CallKit
   deactivation/reactivation. Only a still-unanswered call may resume ringback; an answered/ended call must not.

Record actual results, deviations and route per action; leave unobserved fields blank (pending).

| Observation | Recorded result |
|---|---|
| Date / operator / build / source identity | |
| A and B device models / iOS versions; server / TURN versions | |
| Voice: two audible cadences, receiver, volume, minimize/restore | |
| Video: same audible cadence, speaker/current route, denied camera | |
| Answer: tone-to-speech handoff and no restart (voice / video) | |
| Decline, caller hangup, CallKit End: silence after screen/banner dismissal | |
| Remote-timeout cleanup (peer/version producing `reason: timeout`) | |
| Automatic deadline producer / unattended timer expiry (pending) | |
| Bluetooth / wired route and volume; interruption/deactivation/reactivation | |
| Deviations / supporting recording or evidence location | |

## MSGR-8.12-IOS — two-way audio on both answer paths

Status: **pending, not executed**. The automated proofs pin the mechanism only: `CallKitBridge.perform(.answer)`
configures the session (`prepareForAnswer`) before CallKit fulfils the answer and activates it, and
`CallAudioActivation` re-delivers an activation that landed before the call's configuration, once per activation
(CallAudioActivationOrderTests, CallKitActionTests, CallKitBridgeTests; the ordering seam is new, so those tests were
not run against the pre-fix tree, and the one-way-audio repro itself is device-only). Neither a
simulator nor a unit test establishes audible output; this procedure does.

Use two physical iPhones running iOS 17+ (B = the iOS callee), registered as accepted, unblocked peers, a dev-signed
build with the VoIP push entitlement, the APNs sandbox, a reachable msgr-server and TURN service. Record the exact
build/source identity, device/iOS versions and service versions.

1. **Foreground Accept.** With msgr open on B (after playing an in-app message cue, so the session starts `.ambient`),
   call B from A. Tap Accept on B's call screen. Speak in both directions for at least 60 s: B must hear A, and A must
   still hear B. Lock and unlock B mid-call; both directions must stay audible. End the call.
2. **Lock-screen answer.** Lock B (app in the background or terminated) and call it from A, so the VoIP push reports
   the placeholder first. Answer from the lock screen before the call is named. Speak in both directions for at least
   60 s, including an unlock mid-call; record when B first hears A.
3. Repeat steps 1–2 as video calls (speaker route), and once each with a Bluetooth headset connected.
4. Place a call from B to A (outgoing) and confirm both directions are still audible — the caller-side regression check.
5. Make two answered calls to B back to back (end the first, call again at once); the second must be two-way too.

| Observation | Recorded result |
|---|---|
| Date / operator / build / source identity | |
| A and B device models / iOS versions; server / TURN versions | |
| Foreground Accept: B hears A for the whole call; A hears B (voice / video) | |
| Lock-screen answer of a placeholder: B hears A for the whole call; A hears B (voice / video) | |
| Lock / unlock mid-call; Bluetooth route | |
| Outgoing call from B: two-way audio unchanged | |
| Back-to-back answered calls | |
| Deviations / supporting recording or evidence location | |

## MSGR-8.11-IOS — outgoing ringback audible from a cold launch

Status: **pending, not executed**. The fix and its host / app-hosted coverage are in
[call-ringback.md](call-ringback.md) ("MSGR-8.11-IOS"); no automated check establishes audibility.

Same devices, build identity and services as MSGR-8.10-IOS above. The reported defect was silence on the caller's
side while the call rang, so start from the state that leaves the audio session in `.ambient`:

1. Force-quit msgr on A, relaunch it, play a received voice message (or wait for an in-app message cue) so the
   last category set was not a call's. Place a voice call to B and leave it unanswered for two full six-second
   cadences. Listen on A's receiver: the tone must start while the call screen shows ringing.
2. Answer on B: the tone stops before live speech and never returns. End the call.
3. Repeat step 1, then decline on B; repeat, then hang up on A; repeat, then end through CallKit (lock screen /
   Dynamic Island). Each time the tone stops and does not return.
4. Repeat steps 1–2 for a video call (speaker / current route).

| Observation | Recorded result |
|---|---|
| Date / operator / build / source identity | |
| Cold launch + ambient state, voice: two audible cadences on the receiver | |
| Answer / decline / caller hangup / CallKit End: stop, no tone after | |
| Video from the same state: audible cadence, speaker / current route | |
| Deviations / supporting recording or evidence location | |

## MSGR-5.22-IOS — emoji-only messages

1. Send and receive `👍🏽` and `👨‍👩‍👧‍👦 👍🏽`. Each body should appear at twice the regular text size with the
   conversation background visible around the glyphs, including as the sent message leaves the composer. Spaces
   between emoji should stay visible.
2. Compare with `👍🏽👍🏽👍🏽` and `👍🏽 hi`. Both should use the regular size and the usual bubble for their direction.
3. In light and dark appearances, check the time beneath each emoji-only message and the delivery state beneath
   sent messages as receipts arrive.
4. Reply to a message with `👍🏽` and check that the quote stays readable on the conversation background.

`EmojiMessageRowRenderTests` checks the production row's emoji size, bubble fill, and metadata at rest and during
the outgoing entrance. `ConversationPresenterTests` covers grapheme counting and verifies that attachment captions
and system rows keep their regular presentation.

## MSGR-5.18-IOS — reaction selection dismisses the menu and extended picker

**Status: PENDING.** The original live observation has not been verified. This procedure and the seeded UI tests do
not establish a live pass.

On a registered iPhone running iOS 17+, use an accepted conversation, a reachable relay and a peer:

1. Long-press a message. Select each quick emoji (❤️, 👍, 👎, 😂, 😮, 😢), reopening the menu each time. Each selection
   must close the palette and context menu through the normal dismissal transition, without another gesture. Check
   that the selected reaction is applied locally and received by the peer as before.
2. On a message with your own reaction, long-press and select that same emoji again. The menu must close immediately;
   check that the reaction is removed locally and at the peer.
3. Long-press a message, choose More reactions and select 🎉. Both the sheet and original context menu must be gone
   without another dismissal gesture. Reopen More reactions and select the same own emoji to remove it; both
   presentations must close again. Check the add and removal locally and at the peer.

`MessageContextMenu` explicitly enables menu-action dismissal on the quick palette. Every quick button retains its
existing reaction callback; More retains `ConversationView`'s immediate `reactionTarget = nil` after selection.
Dismissal does not wait for reaction delivery.

`ConversationReactionUITests` covers all six quick selections and quick/extended own-reaction selections, with
positive menu/sheet preconditions and bounded `UIWait.standard` predicate waits for disappearance. It attaches
dismissal screenshots and, on failure, an accessibility tree. Screenshot protection remains enabled. Its
`conversation` / `conversation-pinned` fixtures use no-op messaging, so they cannot prove persistence or peer
delivery. Existing `ConversationModelInteractionTests/testReactingSendsAndReactingWithOwnEmojiTakesItBack` and
`InteractionProcessingTests/testAChangedReactionReplacesTheSendersRowAndRemoveClearsIt` cover reaction dispatch and
encrypted replacement/removal separately. UI and unit tests, including pre-fix reproduction, are unrun in this
implementation step; the controller owns their execution.

Record the app revision, iPhone/iOS version, date/operator and local/peer outcomes for each path before marking the
live observation passed.

## MSGR-17.1-IOS — AC2: full-suite nightly canary at the repair commit

**Superseded (2026-11-27):** CI is unit-only; `ui-regression-nightly.yml` and `test_ui_nightly.py` were removed
(`.github/testflight/test_ci_unit_only.py` pins that no workflow runs UI). Kept as history; this canary can no longer
be run.

**Status: PENDING.** Nothing below has been observed yet; a procedure, a fixture, a focused run or a local gate does
not establish a live pass. Original obligation, verbatim:

> Given the nightly workflow, when a full-suite canary runs at the repair commit, then all required jobs pass and its
> producer receipt identifies that commit; the default-branch schedule is configured and enabled.

Already proven locally before merge (automated, not this step): `make nightly-check`
(`.github/testflight/test_ui_nightly.py`, part of `make gate-checks` and CI's `release-config` job) asserts the
checked-in `ui-regression-nightly.yml` has a valid cron schedule and `workflow_dispatch`, calls the whole reusable
gate exactly once and unconditionally, that a non-PR run selects `UI_TEST_MODE=full`, that the simulator leg writes
`build/ui-selection.json` and always uploads it as `ui-regression-receipt-<attempt>`, and that the receipt records
`head` and `workflowRun`. What only GitHub can show is the run itself and the workflow's enabled state.

**Required identity:** the repair commit `<sha>` = the MSGR-17.1-IOS commit as pushed (the PR head, and after merge
the squash commit on `main`); record which one was run. A run at any other SHA does not count.

**Actions**

1. `REPO=jonathan132c/msgr-ios; SHA=<repair commit>; BRANCH=<branch whose head is SHA>`;
   confirm `gh api repos/$REPO/commits/$BRANCH --jq .sha` prints `$SHA`.
2. Dispatch the canary: `gh workflow run ui-regression-nightly.yml --repo $REPO --ref $BRANCH`.
3. Find it: `gh run list --repo $REPO --workflow ui-regression-nightly.yml --branch $BRANCH --event workflow_dispatch
   --json databaseId,headSha,status,conclusion,url --limit 5`; take the newest run whose `headSha` is `$SHA` as `RUN`.
4. Wait for it: `gh run watch $RUN --repo $REPO --exit-status` (exit 0 only if it concluded `success`).
5. Jobs: `gh run view $RUN --repo $REPO --json jobs --jq '.jobs[] | [.name, .conclusion] | @tsv'`.
6. Receipt: `gh run download $RUN --repo $REPO --pattern 'ui-regression-receipt-*'
   --dir docs/evidence/msgr-17-1-ios/canary-$RUN`, then
   `jq '{mode, head, dirty, workflowRun, complete, exitCode}' docs/evidence/msgr-17-1-ios/canary-$RUN/*/ui-selection.json`.
7. Default-branch schedule: `gh api "repos/$REPO/contents/.github/workflows/ui-regression-nightly.yml?ref=main"
   --jq .content | base64 -d | grep -A2 'schedule:'` and
   `gh api repos/$REPO/actions/workflows/ui-regression-nightly.yml --jq '{state, path}'`.

**Expected observation**

- Step 4 exits 0; step 5 lists `full / release-config`, `full / package`, `full / simulator` and `full / build`, every
  one `success`.
- Step 6 prints `"mode": "full"`, `"head": "<SHA>"`, `"workflowRun": "<RUN>"`, `"complete": true`, `"exitCode": 0`
  (record `dirty` as printed; on the runner it reflects only generated, untracked build inputs).
- Step 7 shows a `cron:` line under `schedule:` on `main` and `"state": "active"`.

**Recorded evidence** (stored in `docs/evidence/msgr-17-1-ios/canary-<RUN>/`; a blank field means not observed, never
passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| Repair commit SHA run (PR head or `main` squash) | |
| Canary run URL and id | |
| Job conclusions (release-config, package, simulator, build) | |
| Receipt `mode` / `head` / `dirty` / `workflowRun` / `complete` / `exitCode` | |
| `main` cron line and workflow `state` | |

## MSGR-17.9-IOS — unit-only nightly ships to TestFlight

**Status: PENDING.** Nothing below has been observed yet; local tests do not establish a live run. Obligations:
AC1 — a nightly triggered on `main` lists no UI-test job or step, its logs show no XCUITest execution, and the unit
suite gated it (since the nightly stopped re-running it, through `main-ci`: the quality gate's push or dispatch run
passed on the same commit); AC2 — on passing unit tests the upload step completes and logs the uploaded build number;
AC3 — on failing unit tests no upload is attempted (a commit whose gate run failed fails `main-ci`, which skips `upload`).

Already proven locally before merge (automated, not this step): `.github/testflight/test_schedule.py` (CI's
`release-config` job) asserts that no `testflight.yml` job calls the quality gate or runs `xcodebuild test`,
`ui-tests.py`, a `platform=iOS Simulator` destination or a UI-running `make` target, that a `main-ci` job runs
`main_ci.py` with the run's token and exactly `contents: read` + `actions: read`, with no `continue-on-error` on
the job or its check step, no `if` on that step and no status function in the job's `if`, that a `release-config` job runs the
`.github/testflight` tests and `check.rb`, and that `upload` needs both with no status function in its condition
(AC3's dependency graph); `test_main_ci.py` pins `main_ci.py`'s pass / wait / fail decisions; `test_ci_unit_only.py` pins that the gate runs
the unit suite and every lint, format and plist leg the nightly no longer repeats — each assertion proven able to go red on a mutated copy.
The separate full UI nightly (`ui-regression-nightly.yml`) was removed on 2026-11-27 (unit-only CI,
`test_ci_unit_only.py`).
`test_version.py` asserts the "Upload to TestFlight" step logs `Uploaded build ${BUILD_NUMBER} (version ${APP_VERSION}) to TestFlight` after
`-exportArchive`, from the upload attempt's planned identity. A dispatched run performs a REAL TestFlight upload.

**Actions** (after merge, on `main`)

1. `REPO=jonathan132c/msgr-ios`; dispatch: `gh workflow run testflight.yml --repo $REPO --ref main` (no inputs).
2. Find it: `gh run list --repo $REPO --workflow testflight.yml --branch main --event workflow_dispatch
   --json databaseId,headSha,status,conclusion,url --limit 5`; take the newest as `RUN`.
3. Wait: `gh run watch $RUN --repo $REPO --exit-status`.
4. Jobs: `gh run view $RUN --repo $REPO --json jobs --jq '.jobs[] | [.name, .conclusion] | @tsv'`.
5. Logs: `gh run view $RUN --repo $REPO --log > /tmp/nightly-$RUN.log`, then
   `grep -c 'xcodebuild test\|XCUITest\|Test Suite .*UITests' /tmp/nightly-$RUN.log`,
   `grep -m1 'The quality gate passed on' /tmp/nightly-$RUN.log` and `grep 'Uploaded build' /tmp/nightly-$RUN.log`.

**Expected observation**

- Step 4 lists exactly `version`, `main-ci`, `release-config`, `archive-check`, `upload`, `distribute` (no
  `regression / …` or simulator job), each `success`.
- Step 5: the UI count is `0`; `main-ci` logs `The quality gate passed on <head SHA>:` with the gate run's URL; one
  `Uploaded build <run>.<attempt> (version <epoch>.<run>.<attempt>) to TestFlight` line from `upload`.
- AC3 needs no forced failure: `upload`'s `needs: [version, main-ci, release-config]` is the dependency graph the criterion accepts.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| Run URL and id, head SHA | |
| Job list and conclusions | |
| UI-test log match count / `The quality gate passed on` line | |
| `Uploaded build` log line | |

## MSGR-20.7-IOS: the supplied notification sound on a device

`LocalMessageNotifierSoundTests`, `NotificationServiceSoundTests` and the app-hosted `BundledSoundTests` pin the sound
NAME on both paths and the file's place and bytes in the built `Msgr.app`; only a physical phone can show that iOS plays
it. Two phones (Alice, Bob) registered against the same relay, Bob's phone NOT muted and its ring/silent switch on ring.

1. Bob backgrounds msgr and locks the phone. Alice sends a text. Expected: the extension-rewritten alert plays the
   supplied `notification.wav` (a short rising interface tone, 2.3 s), not the iOS default tri-tone.
2. Bob leaves msgr in the background, unlocked, with the socket connected (within its background grace). Alice sends a
   text. Expected: the app's own banner plays the same `notification.wav`.
3. Alice sends two texts from two different conversations in one burst while Bob's phone is locked and the app is
   suspended. Expected: one sound for the wake, never two.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: sound heard (named / default / none) | |
| Step 2: sound heard (named / default / none) | |
| Step 3: number of sounds | |

## MSGR-20.8-IOS: the in-app incoming cue on a device

`DeliveryModelSoundTests`, `DeliverySoundRelayTests` and `MessageStoreSoundContextTests` pin WHEN the cue plays (active,
unlocked, eligible, once per second) through a fake player on macOS; the live `MessageSounds` (`#if os(iOS)`, `.ambient`)
is compiled out of `swift test`, so only a physical phone can show what iOS does with the cue. Two phones (Alice, Bob)
registered against the same relay; Bob's ring/silent switch on ring, msgr open and unlocked.

1. Bob is on the chat list. Alice sends a text. Expected: `message_incoming` plays once, no banner.
2. Bob opens Alice's conversation. Alice sends a text. Expected: the cue plays once while the conversation is open.
3. Bob flips the ring/silent switch to silent. Alice sends a text. Expected: no cue (`.ambient` honours the switch).
4. Bob plays music in another app, returns to msgr (switch on ring). Alice sends a text. Expected: the cue mixes with
   the music, which neither pauses nor ducks, and keeps playing after the cue.
5. Bob mutes Alice (contact profile, Mute notifications On). Alice sends a text. Expected: no cue. In a muted group, a
   text containing `@<Bob's member name>` still plays the cue; one without it does not.
6. Alice sends five texts in quick succession (within one second of arriving). Expected: one cue.
7. Bob turns App lock on and backgrounds msgr past the 30 s grace, then returns to the lock screen without unlocking.
   Alice sends a text. Expected: no in-app cue while the lock screen is up.
8. Bob plays one of Alice's voice messages to its end (which leaves the shared session in `.playAndRecord`), then
   flips the ring/silent switch to silent. Alice sends a text. Expected: no cue — `MessageCueSession` re-asserts
   `.ambient` at every play, not only at launch. Switch back to ring, start music in another app, return; Alice
   sends a text. Expected: the cue mixes with the music, which keeps playing.

`MessageCueSessionTests` pins step 8's logic on macOS (each cue starts only once the session reads `.ambient`, after
another component changed it; a session refusing `.ambient` plays nothing); the steps above record what iOS does.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: cues heard | |
| Step 2: cues heard | |
| Step 3: cues heard | |
| Step 4: music interrupted? (yes / no) | |
| Step 5: muted direct / muted group plain / muted group mention | |
| Step 6: cues heard | |
| Step 7: cues heard | |
| Step 8: cues heard on silent / music interrupted? (yes / no) | |

## MSGR-20.2-IOS: the outgoing cue on a device

`OutgoingSoundTests` pins WHEN the cue plays (once per accepted text or attachment send — 1:1, Note to Self and group —
and never for a blank composer, a refused send, an edit or a later delivery receipt) through the production
`ConversationModel` handlers and a fake player on macOS; the live `MessageSounds.shared` (`#if os(iOS)`, `.ambient`) is
compiled out of `swift test`. One phone (Alice) registered against a relay, one peer (Bob), msgr open, unlocked, the
ring/silent switch on ring.

1. Alice sends Bob a text. Expected: `message_outgoing` plays once, when the send is accepted (the bubble reads Sent).
2. Alice sends Bob a photo, then a file. Expected: one cue per accepted attachment.
3. Alice sends a text in a group and in Note to Self. Expected: one cue each.
4. Alice taps Send with an empty composer. Expected: no cue.
5. Alice turns on Airplane Mode and sends a text, then an attachment. Expected: no cue ("Message not sent.").
6. Airplane Mode off; Bob's phone receives Alice's earlier text (its status moves to Delivered). Expected: no second cue.
7. Alice flips the ring/silent switch to silent and sends a text. Expected: no cue (`.ambient` honours the switch).
8. Alice plays music in another app, returns to msgr (switch on ring) and sends a text. Expected: the cue mixes with
   the music, which neither pauses nor ducks.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: cues heard | |
| Step 2: cues heard (photo / file) | |
| Step 3: cues heard (group / Note to Self) | |
| Step 4: cues heard | |
| Step 5: cues heard (text / attachment) | |
| Step 6: cues heard | |
| Step 7: cues heard | |
| Step 8: music interrupted? (yes / no) | |

## MSGR-24.1-IOS — background database locks

Requires a signed build with App Group and Notification Service Extension capabilities,
a physical iPhone trusted by `devicectl`, a second registered device, and working relay/APNs.
Record the build, device and OS; reproduce on the reported iPhone 17 Pro / iOS 27.3 when available.

1. Export a baseline before starting (from the repository root):

   ```sh
   xcrun devicectl device copy from --device 'iPhone 17 Pro' --domain-type systemCrashLogs --source . --destination .build/msgr-24-1-ios-crashlogs-before
   ```

2. Open msgr, then background it while the second device sends messages. Reopen and confirm
   every message arrives once. Repeat **20 times**, recording each cycle and any failure.
   Include returns before and after the ten-second grace, and push wakes while it stays backgrounded.
3. Export again:

   ```sh
   xcrun devicectl device copy from --device 'iPhone 17 Pro' --domain-type systemCrashLogs --source . --destination .build/msgr-24-1-ios-crashlogs-after
   rg -n --glob 'Msgr-*.ips' '0xdead10cc' .build/msgr-24-1-ios-crashlogs-before .build/msgr-24-1-ios-crashlogs-after
   ```

4. Compare report identities and timestamps against the baseline: no **new** Msgr report may contain
   `0xdead10cc`. Retain both exports, the build/device/OS record and the twenty-cycle checklist.
   Pre-existing reports do not indicate a regression. Simulator tests cannot establish this device result.

## MSGR-24.3-IOS — Backgrounding does not trigger a suspension kill

**Status: PENDING.** Nothing below has been observed yet; a focused run or a local gate does not establish a device
pass. Obligation: moving the app to the background does not terminate it abnormally — no crash-report pop-up, and the
device's crash logs record no `0xdead10cc` (or other) termination for Msgr from the backgrounding.

Verified locally (automated, not this step): `DeliveryCoordinatorSuspensionTests` — the scene's expiry
(`stopBackgroundWork`), the grace's completion (`enterBackground` answering true) and a push wake's expiry
(`stopDrainForSuspension`) each return only after the envelope in hand released `msgr.delivery.lock` (red before the
fix), and a frame read after the scene's stop is refused unacked. What only this step can show: RunningBoard's
termination and the system crash-report prompt, which exist on neither `swift test` nor the simulator.

Same prerequisites as MSGR-24.1-IOS above (signed build, physical iPhone trusted by `devicectl`, a second registered
device, local msgr-server as in "MSGR-4.2-IOS — register against a local server").

1. **Before the fix (the cause):** install a build of the parent commit, open msgr, background it after ~2 s while the
   second device sends a message, and wait for the prompt. Export the logs and confirm the reason and the locked file:

   ```sh
   xcrun devicectl device copy from --device 'iPhone 17 Pro' --domain-type systemCrashLogs --source . --destination .build/msgr-24-3-ios-crashlogs-before
   rg -n --glob 'Msgr-*.ips' '0xdead10cc|msgr\.delivery\.lock|notifications\.lock|msgr\.sqlite' .build/msgr-24-3-ios-crashlogs-before
   ```

   If the report names only `msgr.sqlite` / `-wal` / `-shm` (not one of the two `.lock` files), stop: the fix does not
   match the cause and the ticket must be re-aimed.
2. **After the fix:** install the MSGR-24.3-IOS build. Repeat the open → background after ~2 s → reopen or wait cycle
   **at least 5 times**, including one cycle where the second device sends during the ten-second grace and one push
   wake while backgrounded. Record each cycle and whether any prompt appeared.
3. Export again and compare against the step-1 export (new reports only):

   ```sh
   xcrun devicectl device copy from --device 'iPhone 17 Pro' --domain-type systemCrashLogs --source . --destination .build/msgr-24-3-ios-crashlogs-after
   rg -l --glob 'Msgr-*.ips' . .build/msgr-24-3-ios-crashlogs-after
   ```

4. Pass: no prompt in any cycle and no new Msgr report attributable to the backgrounding (`0xdead10cc` or otherwise).
   An unrelated jetsam under memory pressure is recorded as such, not as a pass or fail of this step.

**Recorded evidence** (stored in `docs/evidence/msgr-24-3-ios/`; a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Pre-fix build SHA / termination reason / locked file named | |
| Fixed build SHA / cycles run / prompts seen | |
| New Msgr reports after the fix | |

## MSGR-20.5-IOS: In-app sounds toggle (device)

On a real iPhone (the simulator's audio routing hides the difference), with the ring/silent switch on ring and a
second registered device to message from:

1. Fresh install, register, open Settings → Privacy. Under Messages, "In-app sounds" reads On and its footer reads
   "Play a sound for messages you send and receive while the app is open".
2. With the app open on the chat list, send a message from the second device: `message_incoming` plays. Send a text
   from this phone: `message_outgoing` plays.
3. Turn In-app sounds off. Without relaunching, repeat step 2: nothing plays for either message.
4. Background the app (Home), send a message from the second device: the notification banner arrives WITH its
   `notification.wav` sound — the switch never silences system notifications.
5. Reopen the app, turn In-app sounds back on (no relaunch) and send a message from the second device: `message_incoming`
   plays once.
6. Turn it off, force-quit and relaunch: Privacy still reads Off and step 2 stays silent.

## MSGR-9.7-IOS — AC3: Privacy's last backup from the live server, one upload for manual + scheduled

**Status: PENDING.** Nothing below has been observed yet; a procedure, a fixture, a focused run or a local gate does
not establish a live pass. Original obligation, verbatim:

> Given GET /backups/info, Privacy displays On · last backup <relative> from the verified success time;
> a manual run uses the same coordinator and concurrent manual/scheduled requests produce one upload.

Verified locally (automated, not this step): `BackupLifecycleTests/testThePrivacyRowShowsTheServerVerifiedLastBackup`
and `testTheServerTimeNeverTurnsAPendingRowOn` (the row over a stubbed `GET /v1/backups/info`),
`PrivacyRowPresenterTests` (`PrivacyRowPresenter.secureBackupsValue` / `relativeTime`),
`BackupTaskHandlerTests/testAConcurrentBackUpNowAndScheduledRunUploadOnce` (the production `makeBackupRunning`
coordinator, one PUT for two overlapping runs) and `BackupOffUITests/testPrivacyShowsTheLastVerifiedBackup`
(`-msgr-ui-test-backups info-on`, scripted, no server). What only this step can show: the real msgr-server's
`archiveUpdatedAt` reaching the row, and the OS-launched `app.msgr.backup` task overlapping a real Back up now on a
signed build.

**Required identity:** a signed Debug build of the MSGR-9.7-IOS commit `<sha>` as pushed (the PR head, or after merge
the squash commit on `main`) and the msgr-server commit it ran against; a build of any other SHA does not count.

**Actions**

1. Install the build on a physical iPhone on Wi-Fi, register against a local msgr-server (as in
   "MSGR-4.2-IOS — register against a local server") and set up backups on the free tier (as in "MSGR-9.3-IOS");
   Privacy reads **Pending first backup**.
2. Privacy → **Secure backups** → **Back up now**; wait for it to finish. Go back to Privacy.
3. Read the server's `GET /v1/backups/info` request and answer in its log (note `archiveUpdatedAt`); wait at least two
   minutes, leave Privacy and open it again.
4. Turn backups off and set them up again (so no success is recorded and the 20 h rule cannot defer). Attach Xcode's
   debugger, pause, and run
   `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"app.msgr.backup"]`;
   continue, and within a second tap **Back up now** on the configured screen.
5. Count the server's `POST /v1/backups/upload-url` requests and object-store PUTs for this backupId during step 4;
   then reopen Privacy.
6. Save the server log excerpt, the device console (Msgr process) and a screenshot of Privacy after steps 3 and 5.

**Expected observation**

- Step 2: Privacy reads **On · last backup just now**.
- Step 3: the logged request carries `X-Backup-Id` / `X-Backup-Signature` and NO `Authorization` header; after the
  wait the row reads **On · last backup 2 minutes ago** (or more), i.e. derived from the server's `archiveUpdatedAt`,
  not from the tap.
- Step 4: exactly one of the two runs uploads; the other ends `.busy` (Back up now shows its failure copy, or the task
  completes and re-submits its next 03:00 request) — never a second archive.
- Step 5: ONE `upload-url` and ONE PUT; Privacy reads **On · last backup just now**.
- No recovery key, derived key or presigned URL appears in the device console.

**Recorded evidence** (stored in `docs/evidence/msgr-9-7-ios/ac3-manual/`; a blank field means not observed, never
passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| iOS commit SHA built / msgr-server commit | |
| Device / iOS version | |
| Step 2: Privacy row | |
| Step 3: `archiveUpdatedAt` / Privacy row after the wait | |
| Step 4: which run uploaded / the other's outcome | |
| Step 5: `upload-url` count / PUT count / Privacy row | |
| Artifacts saved (log excerpt, console, screenshots) | |

## MSGR-23.12-IOS: a video story plays with sound on a device

`StoryViewerUITests.testAVideoPlaysWithSoundAndItsBarFillsOverItsDuration` pins that the viewer's `AVPlayer` runs
(rate 1) unmuted over the decrypted file and that the bar fills over the video's duration; only a physical phone can
show the sound is heard. Two phones (Alice, Bob) with Stories on, Bob's ring/silent switch on ring.

1. Alice posts a video story with audible sound. Bob opens Stories, taps Alice's row. Expected: the video plays with
   its sound through the speaker; the current bar fills over the video's length, then the next story or row opens.
2. Bob taps Pause. Expected: the video and its sound stop and the button reads Play; Play resumes both.
3. Bob long-presses the stage for 3 s. Expected: the video and the bar hold until release.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: sound heard (yes / no) / bar length matched the video | |
| Step 2: sound stopped and resumed | |
| Step 3: held for the press | |

## MSGR-23.24-IOS — Own-story viewer shows the profile picture

**Status: PENDING.** Nothing below has been observed yet; a procedure, a fixture, a focused run or a local gate does not
establish a live pass, and a blank field below means not observed, never passed.

What is automated (not this step): `OwnStoryViewerAvatarTests` renders the production own viewer over a real encrypted
store holding a saved profile picture and measures the header — the picture fills exactly the 36 pt tile, no initials
over it, and the initials when there is no picture or the stored bytes do not decode; `StoriesModelOwnStoryTests`,
`StoryViewerOwnAvatarTests` and `OwnStoryAvatarWiringTests` pin the model, the tile's state and the shell's read of
`local_profile.avatar`; `OwnStoryAvatarUITests` samples the 36 pt tile's pixels on a simulator
(`-msgr-ui-test-stories-own-avatar`). What only this step shows: a photo you picked yourself, through the real photo
picker, on a physical phone.

**Actions**

1. On an iPhone (or simulator) on iOS 17+ with this commit's build and a registered account, open Settings → Profile
   (`settings-row-profile`) → **Add photo** (`profile-photo`), pick a photo, and tap **Save** (`profile-save`).
2. Open the Stories tab → **New text story**, type "Avatar check" and tap **Post**.
3. Tap the **My story** card's image (`stories-my-image`) to open your story.
4. Look at the 36 pt rounded-square tile at the top left, left of "My story".
5. Close the viewer. Open Settings → Profile → **Remove** (`profile-photo-remove`) → **Save**. Switch back to the Stories
   tab and repeat steps 3 and 4.
6. Close the viewer and open any contact's story row.

**Expected observation**

- Step 4: the photo you chose, cropped to fill the rounded-square tile, with no initials drawn over it.
- Step 5: your account's initials on the tile's tint, as before this ticket.
- Step 6: that contact's tile still shows their initials (received stories carry no picture).

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 4: the chosen photo fills the tile, no initials (yes / no) | |
| Step 5: initials after Remove (yes / no) | |
| Step 6: a contact's tile still shows initials (yes / no) | |

## MSGR-9.6-IOS — restore on a fresh install (the MSGR-9.3-IOS restore procedure)

**Status: PENDING.** Nothing below has been observed yet; a procedure, a fixture, a focused run or a local gate does
not establish a live pass. This is the MSGR-9.3-IOS "restore on a fresh install" procedure — a real backup, the saved
key, delete and reinstall, the chats coming back — now executable because MSGR-9.6-IOS ships the restore step. The
MSGR-9.3-IOS setup procedure above is unchanged.

Verified locally (automated, not this step): `BackupRestorerTests` (the seeded store's archive restores row for row into
a fresh store; info signed with the derived key; wrong key, corruption, an invalid record, a failed download and a
cancellation import nothing), `BackupRestoreRoundTripTests` (archives from the production free and paid coordinators),
`BackupRestorePaidMediaTests` (expired free pointer → unavailable with its text; paid bytes back under the derived media
key), `RegistrationRestoreWiringTests` (the committed Android-shape fixture through the production registration path)
and `RegistrationRestoreUITests` (`-msgr-ui-test-backups restore-success|restore-wrong-key`, scripted, no server). What
only this step can show: a real msgr-server and object store, the real Keychain and file protection, a real delete and
reinstall, and the restored chats on a physical phone.

**Required identity:** a signed Debug build of the MSGR-9.6-IOS commit `<sha>` as pushed (the PR head, or after merge
the squash commit on `main`) and the msgr-server commit it ran against; a build of any other SHA does not count.

**Actions**

1. On a physical iPhone, register against a local msgr-server (as in "MSGR-4.2-IOS — register against a local
   server"). Send and receive a few messages with a second device in a 1:1 chat, react to one, pin one, send a photo,
   and write a Note to Self. Set up backups on the free tier (as in "MSGR-9.3-IOS") and write down the 64-character
   recovery key. Tap **Back up now** and wait for **On · last backup just now**.
2. Delete the app (long-press → Remove App → Delete App), reinstall the same build and register the SAME number again.
3. On **Restore from backup**, tap it and type one group wrong (for example swap two characters); tap **Restore**.
4. Fix the group (type it in capitals, with a stray space), tap **Restore**, wait for **Your chats are back**, tap
   **Continue**.
5. Open the 1:1 chat and the Note to Self; scroll to the photo; send a new message to the second device and receive a
   reply.
6. Repeat steps 2–4 after 45 days or with a relay object deleted server-side (`attachments/<id>` removed), and open the
   photo's message.
7. Save the server log excerpt (info / object GETs), the device console (Msgr process) and screenshots of steps 3, 4
   and 5.

**Expected observation**

- Step 3: "That key doesn't open a backup"; nothing is added (the Chats tab is not reachable yet, and step 4's restore
  starts from an empty store).
- Step 4: the logged `GET /v1/backups/info` carries `X-Backup-Id` / `X-Backup-Signature` and NO `Authorization` header;
  the archive GET goes to the presigned URL it returned.
- Step 5: the conversations, messages (own ones on the right), the reaction, the pin and the Note to Self are back; the
  photo downloads; the new message round-trips — the session was made new (safety numbers changed on the second
  device), nothing was copied from the archive.
- Step 6: the photo's message text is there and the photo shows as unavailable; nothing else is lost.
- No recovery key, derived key or presigned URL appears in the device console or the server log.

**Recorded evidence** (stored in `docs/evidence/msgr-9-6-ios/fresh-install-manual/`; a blank field means not observed,
never passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| iOS commit SHA built / msgr-server commit | |
| Device / iOS version | |
| Step 3: wrong-key copy shown / store empty | |
| Step 4: info request headers / archive GET | |
| Step 5: chats, reaction, pin, Note to Self, photo, new round trip | |
| Step 6: expired photo shown unavailable, text kept | |
| Artifacts saved (log excerpt, console, screenshots) | |

## MSGR-4.28-IOS: other apps' audio keeps playing while msgr is open

`LaunchAudioSessionTests` (app-hosted, the real shared session) and `MessageCuePlayersTests` (`swift test`) pin the
on-device precondition: the in-app cue players, the only audio the launch path builds, are prepared only after the
session reads the mixable `.ambient` (deferred while a call or the recorder holds it), so launch never leaves the
non-mixable default `.soloAmbient` behind; the delegate also confirms `.ambient` at launch and on every foregrounding
(`LaunchAudioSession`), and `LaunchAudioSessionUITests` launches, backgrounds and foregrounds the real app and reads its
live category through the DEBUG `-msgr-ui-test-audio-probe`. A simulator hosts no second audio app, so whether another app's audio
actually keeps playing — and resumes after a voice message, a recording or a call — is only observable on a phone. One
registered iPhone with a few conversations, including one voice message; music playing in Apple Music.

1. With msgr force-quit, start music and cold-launch msgr. Expected: the music never pauses or ducks.
2. Browse the chat list, open a conversation, scroll, go back. Expected: the music keeps playing throughout.
3. Background msgr (home gesture) for a few seconds and bring it back. Expected: the music keeps playing.
4. Play the voice message. Expected: the music stops while it plays. Let it play to its end. Expected: the music
   resumes. Repeat, stopping it part-way with the play button. Expected: the music resumes.
5. Hold Record voice message for two seconds and release. Expected: the music stops while recording, then resumes.
6. Place a short voice call (CallKit) and end it. Expected: the music stops for the call and resumes after it ends.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: music interrupted on cold launch? (yes / no) | |
| Step 2: music interrupted while browsing? (yes / no) | |
| Step 3: music interrupted on foreground? (yes / no) | |
| Step 4: music resumed after natural end / after stop | |
| Step 5: music resumed after recording | |
| Step 6: music resumed after the call | |

## MSGR-26.1-IOS — AC1: TestFlight What to Test lists one bullet per change

**Status: PENDING.** Nothing below has been observed yet. A procedure, a fixture, a focused run or a local gate does
not establish a live pass. Original obligation, verbatim:

> When the release pipeline uploads a new iOS build to TestFlight from a branch containing at least two changes merged
> since the previously uploaded build, the uploaded build's TestFlight release description contains a point-form list
> with one bullet per such change. Proof: run the release pipeline on such a branch and read the uploaded build's
> release description back (App Store Connect, or the pipeline's own log of the notes it set).

Already proven locally before merge (automated, not this step): `python3 -m unittest discover -s .github/testflight -p
'test_*.py'` (`test_release_notes.py`: marker selection, one bullet per first-parent commit, the no-changes and
could-not-derive lines, the 4000-character cut, the `$GITHUB_ENV` write) and `ruby .github/testflight/check.rb` (the
`distribute` job's step, `fetch-depth: 0`, `actions: read`, and `changelog: ENV["RELEASE_NOTES"]` in `fastlane
external`). They pin everything up to the string handed to fastlane. What only a live run can show is the Actions API
history, the real git range, and App Store Connect storing that string as the build's What to Test
(docs/testflight-releases.md, "Release notes").

**Required identity:** the commit the run built (`headSha` of `RUN`), the build it uploaded (`<app_version>
(<build_number>)`, e.g. `0.42.1 (42.1)`), and the previous upload's run and commit (`PREV_RUN`, `PREV_SHA`). That
commit must be on or after the MSGR-26.1-IOS commit as pushed (PR head, or after merge the squash commit on `main`).
`PREV_SHA` must be an ancestor of it with at least two first-parent commits between them. A run at an older SHA does
not count.

**Actions**

1. `REPO=jonathan132c/msgr-ios; BRANCH=<branch with the MSGR-26.1-IOS change>; SHA=$(gh api repos/$REPO/commits/$BRANCH
   --jq .sha)`.
2. Find the previously uploaded build: `gh run list --repo $REPO --workflow testflight.yml --limit 30 --json
   databaseId,number,headSha,conclusion`. Starting from the newest run and working down, check
   `gh run view <id> --repo $REPO --json jobs --jq '.jobs[] | select(.name=="upload") | .conclusion'` until one prints
   `success`. Record that run as `PREV_RUN` and its `headSha` as `PREV_SHA`.
3. Check the range: `git fetch origin && git merge-base --is-ancestor $PREV_SHA $SHA && git log --first-parent
   --reverse --format=%s $PREV_SHA..$SHA`. It must exit 0 and print at least two subjects. If it prints fewer, merge
   further changes first. Save the output as `docs/evidence/msgr-26-1-ios/ac1-expected-subjects.txt`.
4. Dispatch a new upload with no inputs: `gh workflow run testflight.yml --repo $REPO --ref $BRANCH`. No other run of
   `testflight.yml` may upload between `PREV_RUN` and this one.
5. Find it: `gh run list --repo $REPO --workflow testflight.yml --branch $BRANCH --event workflow_dispatch --json
   databaseId,headSha,status,conclusion,url --limit 5`. Take the newest run whose `headSha` is `$SHA` as `RUN`, then
   `gh run watch $RUN --repo $REPO --exit-status`.
6. Read the notes the pipeline set: `gh run view $RUN --repo $REPO --log --job <distribute job id>`, the section after
   `TestFlight What to Test notes for this build:`. Save it to `docs/evidence/msgr-26-1-ios/ac1-run-$RUN-notes.txt`.
   Also record the `Uploaded build <build> (version <version>) to TestFlight` line from the `upload` job.
7. Read it back from the store: App Store Connect → msgr → TestFlight → the build from step 6 → Test Details → What to
   Test. Save a screenshot as `docs/evidence/msgr-26-1-ios/ac1-run-$RUN-asc.png`.

**Expected observation**

- Step 5 exits 0. `upload` and `distribute` both conclude `success`.
- Step 6 starts with `Build <app_version> (<build_number>): changes since the previously uploaded build
  (<first 12 of PREV_SHA>):`. It then has one `- <subject>` line per line of step 3's output, in the same order, and
  no other bullets (at least two).
- Step 7 shows the same text as the build's What to Test, character for character (or cut at a whole bullet with
  `... list truncated (N more changes)` only when it is over 4000 characters).

**Recorded evidence** (stored in `docs/evidence/msgr-26-1-ios/`; a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| Branch / commit SHA built (`RUN` headSha) | |
| Build uploaded (version / build number) | |
| `PREV_RUN` / `PREV_SHA` | |
| Run URL and id; `upload` / `distribute` conclusions | |
| Number of subjects in step 3 / number of bullets in step 6 | |
| Step 6 notes file / step 7 screenshot match (yes / no) | |

## MSGR-26.1-IOS — AC2: an empty change range is stated, never blank

**Status: PENDING.** Nothing below has been observed yet. A procedure, a fixture, a focused run or a local gate does
not establish a live pass. Original obligation, verbatim:

> When no changes landed since the previously uploaded build, the uploaded build's release description says so
> explicitly instead of being empty. Proof: trigger the pipeline with an empty change range and read the resulting
> notes.

Already proven locally before merge (automated, not this step): `test_release_notes.py` asserts that an empty range
yields the explicit no-changes line, and that the lane refuses a missing or blank `RELEASE_NOTES` (`check.rb`). What
only a live run shows is the line in a real run's log and in App Store Connect.

**Required identity:** two runs of `testflight.yml` that both uploaded, at the SAME commit `SHA`. That commit must be
on or after the MSGR-26.1-IOS commit as pushed. The first run is `PREV_RUN` (for example AC1's `RUN`), the second is
`RUN`, and no run in between uploaded. Record the build `RUN` uploaded.

**Actions**

1. `REPO=jonathan132c/msgr-ios; BRANCH=<branch>; SHA=$(gh api repos/$REPO/commits/$BRANCH --jq .sha)`. Confirm that
   the most recent `testflight.yml` run whose `upload` job succeeded (as in AC1 step 2) has `headSha` equal to `$SHA`.
   If none does, dispatch one first (`gh workflow run testflight.yml --repo $REPO --ref $BRANCH`) and wait for it.
   Record it as `PREV_RUN`.
2. Without pushing anything to `$BRANCH`, dispatch a new upload with no inputs: `gh workflow run testflight.yml --repo
   $REPO --ref $BRANCH`. Do not use "Re-run" on `PREV_RUN`: that changes the attempt, not the run, and is the
   documented known limitation.
3. Find it and wait as in AC1 step 5 (newest `workflow_dispatch` run whose `headSha` is `$SHA`, not `PREV_RUN`) as
   `RUN`.
4. Read the notes from the `distribute` log as in AC1 step 6. Save them to
   `docs/evidence/msgr-26-1-ios/ac2-run-$RUN-notes.txt`.
5. Read the build's What to Test in App Store Connect as in AC1 step 7. Save a screenshot as
   `docs/evidence/msgr-26-1-ios/ac2-run-$RUN-asc.png`.

**Expected observation**

- Step 3 exits 0. `upload` and `distribute` both conclude `success`.
- Step 4 prints exactly one line: `Build <app_version> (<build_number>): No changes since the previously uploaded build
  (<first 12 of SHA>).` and no bullets.
- Step 5 shows that same line as the build's What to Test. The field is not empty.

**Recorded evidence** (stored in `docs/evidence/msgr-26-1-ios/`; a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator | |
| Commit SHA built by both runs | |
| `PREV_RUN` id / `RUN` id and URL | |
| Build uploaded by `RUN` (version / build number) | |
| `upload` / `distribute` conclusions of `RUN` | |
| Step 4 notes file / step 5 screenshot show the no-changes line (yes / no) | |

## MSGR-19.5-IOS — reaction notifications across two accounts

`ExtensionReactionNotificationTests` (`swift test`) drives the production `NotificationServiceCore.didReceive` with a
REAL encrypted reaction and the relay's content-free payload; `DeliveryModelReactionNotificationTests` pins the app's
local notification and in-app banner; `InAppBannerReactionUITests` (the encrypted in-process relay) and
`NotificationTapReactionUITests` (a delivered SpringBoard notification) drive them on a simulator. A simulator gets no
APNs push, so the push-to-notification path itself — and the wake payload as delivered — is only observable on phones.
Two registered iPhones (A and B, each with notifications allowed) with an accepted chat; A's profile name "Mara
Jennings" as B sees it; Xcode's Console (or `log stream`) attached to B.

1. On B send a text to A. On A react ❤️ to it. With B backgrounded: Expected: one notification titled "Mara Jennings",
   body "Mara Jennings loves your message", with the message sound; tapping it opens the chat with A.
2. Repeat with a photo and a file B sent. Expected: the same "… loves your message" for each (MSGR-5.26-IOS: the copy
   follows the emoji, not the target; the other emoji copy is the MSGR-5.26-IOS section below).
3. Turn B's "Show message text" off and App lock on; repeat step 1. Expected: the same title and body.
4. With B open on a DIFFERENT chat, react from A. Expected: the in-app banner with the same title and body; no system
   notification. With B open on the chat with A: no banner.
5. On A react to a message A sent; on B react to A's message; on A remove a reaction. Expected: no notification on B
   for any of them (B's own reaction never notifies B's other devices either).
6. With B backgrounded, capture the delivered push in B's Console (the `aps` dictionary). Expected: only the relay's
   generic `msgr` / "New message" alert and the `msgr.remote-alert` marker — no name, emoji, aci or message id.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 1: title / body / tap opened chat | |
| Step 2: photo body / file body | |
| Step 3: body with previews off + App lock on | |
| Step 4: banner over another chat / none on A's chat | |
| Step 5: any notification on B? (yes / no) | |
| Step 6: wake payload contents | |

## MSGR-5.26-IOS — Reaction notification copy

A peer's reaction to the user's own message notifies with a body picked by the reaction's emoji and never by what was
reacted to: 👍 "<sender> liked your message", 👎 "<sender> disliked your message", ❤️ "<sender> loves your message",
any other emoji "<sender> reacted to your message", `<sender>` being the reacting contact's display name. Skin tones and
variation selectors are ignored; other hearts (💙 🧡) and ZWJ sequences read "reacted to". The same copy serves the
extension's rewrite of the push, the backgrounded local notification and the in-app banner. Automated pins:
`ReactionNotificationCopyTests` (the mapping), `ExtensionReactionNotificationTests` (a REAL encrypted reaction through
`NotificationServiceCore.didReceive`), `DeliveryModelReactionNotificationTests` (local notification and banner),
`MessageStoreReactionNotificationTests` (the stored emoji), and on a simulator `InAppBannerReactionUITests` and
`NotificationTapReactionUITests`. A simulator gets no APNs push, so the live path is observable only on phones.

Two registered iPhones (A and B, each with notifications allowed) with an accepted direct chat; A's profile name "Mara
Jennings" as B sees it; B has sent A a text. B is backgrounded for steps 1-5 and 7.

1. On A long-press B's text and react 👍. Expected on B: one notification with the message sound, titled "Mara
   Jennings", body "Mara Jennings liked your message"; tapping it opens the chat with A.
2. On A change the reaction to 👎. Expected: "Mara Jennings disliked your message".
3. On A change the reaction to ❤️. Expected: "Mara Jennings loves your message".
4. On A react 😂 from the quick bar, then 🔥 from the extended picker. Expected: "Mara Jennings reacted to your
   message" each time.
5. On A react with a skin-toned 👍 (the extended picker, if it offers one). Expected: "Mara Jennings liked your
   message".
6. Open B on a DIFFERENT chat and react 👎 from A. Expected: the in-app banner titled "Mara Jennings" with "Mara
   Jennings disliked your message" and no system notification. With B open on the chat with A: no banner.
7. On B turn "Show message text" off and App lock on; repeat step 1. Expected: the same title and body, and no message
   text anywhere in the notification.
8. Remove a reaction on A; react on A to a message A sent; lock the chat on B (MSGR-33.10-IOS) and react on A.
   Expected: no notification on B for any of them.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 1: title / body / tap opened chat | |
| Step 2: body | |
| Step 3: body | |
| Step 4: body for 😂 / body for 🔥 | |
| Step 5: body for the skin-toned 👍 | |
| Step 6: banner title / body / system notification posted? / banner on A's chat? | |
| Step 7: title / body with previews off + App lock on | |
| Step 8: any notification on B? (yes / no) | |

## MSGR-4.31-IOS — the composer clears after every send

**Status: PENDING.** The intermittent on-device symptom has not been reproduced or re-checked on hardware; this
procedure and the automated tests below do not establish a device pass.

The reported bug: after tapping Send the composer sometimes kept (or got back) the sent text. `send()` empties the
model synchronously, so the suspected trigger is the field itself — the UIKit text view under
`TextField(axis: .vertical)` committing pending input (a QuickType autocorrection, IME marked text, dictation) back
through its binding after the model cleared. The field now writes through `ConversationModel.composerText`, which
refuses that re-commit for the first field write within `sendEchoWindow` (1 s) of a send
(`ConversationModel+SendClear`).

On a registered iPhone running iOS 17+, in an accepted conversation with a reachable relay, with Predictive and
Auto-Correction on (Settings → General → Keyboard). After every Send below: the composer is empty, Send has turned back
into Record voice message, and the sent message appears in the thread exactly once — check the composer again once it
has appeared.

1. Type `See you tomorow` (misspelt, so the autocorrection is pending) and tap Send without accepting the suggestion.
2. Type and send three short messages as fast as possible, tapping Send right after the last keystroke each time.
3. Add the Japanese (Kana or Romaji) keyboard. Type `こんにちは` and tap Send while the text is still underlined (marked,
   not yet committed).
4. Tap the microphone key, dictate a sentence, and tap Send as soon as the text appears, before dictation ends.
5. Turn on Settings → Developer → Network Link Conditioner (Very Bad Network). Send a message, and while it is still
   pending type a second one and send it. The second text must not be lost while the first is in flight, and neither
   send may refill the composer when it completes or fails.
6. Send a message, then immediately type a new first letter: that letter must stay in the composer.
7. Repeat step 1, then look at the FIELD itself (not the Send button): it must display nothing — no sent text, no
   autocorrected word. Type one letter: the field must hold only that letter, never the sent text plus it (a refused
   re-commit that left the field showing the old text would bring it back here as `See you tomorrowx`).
8. Send `Meet at 5`, then within a second paste `Meet at 6`: the paste must land. Known limit: a paste within 1 s of
   a send that keeps the sent text and changes only its last word to one with the SAME first letter (`Meet at noon`
   → `Meet at nine`) is taken for the autocorrection and dropped; paste again after a second.

`ConversationSendClearTests` covers the single send, rapid consecutive sends, a send while the previous one is held in
flight (succeeding or throwing), text typed after a send, and the field's re-commit (the sent text, its untrimmed
form, the last word autocorrected), that a refused re-commit still invalidates the field's binding, and that a paste
changing the last word lands, against the production model over the encrypted store.
`ConversationDraftUITests/testRapidSendsLeaveTheComposerEmptyAfterEachOne` sends rapidly through the real field on the
`-msgr-ui-test-scroll` launch; XCUITest typing raises no autocorrection or marked text, so only this procedure can
observe the device trigger.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: pending autocorrection | |
| Step 2: rapid sends | |
| Step 3: marked text | |
| Step 4: dictation | |
| Step 5: in-flight send on a bad network | |
| Step 6: first letter after a send | |
| Step 7: field shows nothing after a refused re-commit | |
| Step 8: paste changing the last word | |

## MSGR-4.32-IOS — notification text with the app swiped closed

**Status: PENDING.** The reported symptom (the app swiped closed, "Show message text" on, App lock off, yet the banner
reads "New message") has not been reproduced off a device: every closed-app shape `ExtensionClosedAppPreviewTests`
drives through the production extension shows the text. This procedure is the remaining observable; nothing here
establishes a device pass.

With the app swiped away, no app process runs: a force-quit app gets no `content-available` wake, so the Notification
Service Extension alone drains, decrypts and rewrites the relay's alert (`ExtensionDelivery.run`). While the app is
only backgrounded, its own socket or wake usually stores and banners the message first, so that check does not
exercise the extension's decrypt.

Two registered iPhones (A receives, B sends) on the sandbox relay, notifications allowed on A, an accepted 1:1
conversation between them. On A: Settings → Notifications → "Show message text" ON; Settings → Privacy → App lock OFF.

1. On A, open the app switcher and swipe msgr away. Lock A or leave it on the home screen.
2. From B, send `Closed-app check 1`. A's banner must read B's conversation title and `Closed-app check 1`.
3. On A, open msgr, turn "Show message text" OFF, swipe msgr away again, and send `Closed-app check 2` from B: the
   banner must read B's conversation title and `New message`.
4. On A, turn "Show message text" back ON and App lock ON, swipe msgr away, and send `Closed-app check 3` from B: the
   banner must read B's conversation title and `New message`.

Whenever a banner shows `New message`, record its TITLE: B's conversation title means the extension ran and its gate
hid the text; `msgr` means the extension failed or ran out of time and iOS showed the relay's original alert — two
different causes.

### Reading the body reason in Console.app

Every alert the extension completes logs ONE line naming the input that decided its body (`NotificationBodyReason`,
written by `NotificationBodyReasonLog`): `body-reason=<token> error=<type name|none>`, public, with no message text,
title, identifier or key. To read it from one closed-app run:

1. Connect A to a Mac by cable, open Console.app, select A under Devices and press Start (Action → Include Info
   Messages is not needed: the line is a notice).
2. In the search field enter `subsystem:com.jonathanecole.msgr.NotificationService` and add
   `category:notification-body`.
3. Run step 2 above (app swiped away, toggle on, lock off). One line appears per push; copy it.

| Token | Meaning (body) |
|---|---|
| `text-shown` | setting on, App lock off, text found (the text) |
| `previews-off` / `previews-unreadable` | "Show message text" stored off / could not be read (`New message`) |
| `app-lock-on` / `app-lock-unreadable` | App lock stored on / its row could not be read (`New message`) |
| `text-absent` / `text-lookup-failed` | no stored text for the message / the lookup failed (`New message`) |
| `store-open-failed` / `keychain-unavailable` / `client-unavailable` | the run never drained (original alert) |
| `drain-expired` / `drain-failed` / `drain-incomplete` / `stored-unannounced` / `store-failed` | the drain or a later store step failed (original alert) |
| `reaction` / `nothing-new` | a reaction notification / the empty content |

`error=` names the failing read's error TYPE (`MsgrStorageError`, `DeliveryFailure`, …) or, for
`keychain-unavailable`, the fixed launch reason (`readFailed`, `registrationMissing`, …). File the cause the line names
as its own fix ticket; this ticket changes no gate.

**Recorded evidence** (a blank field means not observed, never passed)

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: toggle on, lock off — title and body | |
| Step 2: Console.app `body-reason` line | |
| Step 3: toggle off — title and body | |
| Step 4: lock on — title and body | |

## MSGR-28.4-IOS — share a photo from Photos and a link from Safari into a chat

**Status: PENDING.** This is AC1's attended device demo for the system share sheet, which XCUITest does not drive
here (another app's activity view, and msgr possibly behind its More list on first install). Nothing below has been
run on hardware yet; a blank field means not observed, never passed.

What is automated: `make extension-check` asserts the built app embeds `PlugIns/ShareExtension.appex` with point
`com.apple.share-services`, and `make plist-check` its plist (activation rule: text, one web link, one image) and
entitlements (the App Group, ONLY the shared keychain group); `ShareFlowTests` / `ShareOutboxEncryptionTests` drive
the extension's production hand-off with real `NSItemProvider`s (nothing readable is written outside the encrypted
stores; Cancel writes nothing; an abort deletes what it sealed); `ShareInboxUITests` drives the app half on a
simulator (a pending link opens the chat with the link in its composer, a pending photo opens its attachment preview).

On a registered iPhone running iOS 17+ with a TestFlight (or locally signed Release) build of this commit, a peer device
registered in an accepted 1:1 conversation, and a reachable relay:

1. Open Photos, select one photo, tap Share. msgr is offered in the app row (if not, tap More and turn msgr on).
2. Tap msgr: the "Send to" picker lists the chat list's conversations (no blocked chat, no message request); every row
   and Cancel is comfortably tappable.
3. Tap Cancel: the sheet closes, msgr shows nothing new when opened (no draft, no attachment preview).
4. Repeat step 1, tap msgr, choose the peer's conversation: the sheet closes.
5. Open msgr: it opens that conversation with the photo in the attachment preview. Tap Send: the photo arrives on the
   peer device (metadata stripped, as every photo send), shown as a normal message with the padlock state of any other.
6. Open Safari on any https page, tap Share → msgr → the same conversation; open msgr: the link is in that chat's
   composer (after any draft it already had). Tap Send: it arrives on the peer as a normal text message.
7. Share a photo, choose a chat, and before opening msgr, check Files → On My iPhone and a Mac's Finder backup browse:
   no copy of the photo or the link exists outside msgr (the App Group container is not user-visible; the sealed file
   is excluded from backups).

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: msgr offered for a photo | |
| Step 2: picker lists the right chats | |
| Step 3: Cancel leaves nothing | |
| Step 5: photo arrives on the peer | |
| Step 6: Safari link placed and arrives on the peer | |
| Step 7: no plaintext copy visible | |

## MSGR-28.1-IOS — a recent conversation in the share sheet's suggestion row, shared into directly

**Status: PENDING.** This is AC1's attended device check of the system-rendered suggestion row: iOS draws that row from
the app's donations by its own heuristics, so no local check can show it. Nothing below has been run on hardware yet; a
blank field means not observed, never passed.

What is automated: `ConversationDonationTests` drive the production composer sends through the real
`LiveConversationMessaging` and assert an accepted text, group text or attachment donates its conversation id exactly
once (an empty composer or a refused send donates nothing), and that the donated `INSendMessageIntent` carries only
`conversationIdentifier` and the conversation title (no recipient, aci, number or message text); `make plist-check`
asserts the share extension declares `IntentsSupported: [INSendMessageIntent]`; `ShareIntentResolutionTests` resolve
the intent's identifier (a listed chat goes direct; unknown, deleted, blocked, request or no store is the picker; App
lock is locked); `DirectShareEncryptionTests` drive the direct route through the SAME `ShareFlow` → `ShareOutbox`
hand-off and find no plaintext outside the encrypted stores.

What only this check shows: that iOS actually surfaces the donated conversation, and that a tap launches the extension
WITH the intent (`extensionContext.intent`). If the intent arrives nil, the route silently degrades to the picker
(step 4 shows the picker instead of closing) — record that as a FAIL, not a pass.

On a registered iPhone running iOS 17+ with a TestFlight (or locally signed Release) build of this commit, a peer device
registered in an accepted 1:1 conversation, and a reachable relay:

1. In msgr, send the peer two or three texts (each accepted send donates the conversation). App lock off.
2. Open Photos, select one photo, tap Share. The top suggestion row shows the peer's conversation with msgr's badge
   (it may take a few sends or a minute to appear).
3. Read the row: the suggestion is named by the conversation title, never a phone number.
4. Tap that suggestion: the sheet closes WITHOUT showing the "Send to" picker.
5. Open msgr: it opens that conversation with the photo in the attachment preview; tap Send — it arrives on the peer.
6. Turn App lock on, repeat steps 2 and 4: the extension shows "App lock is on. Open msgr to share." and writes nothing.
7. Block the peer, repeat steps 2 and 4 while the suggestion still shows: the picker opens instead (the blocked chat
   not listed) and nothing is staged for it.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 2: conversation shown in the suggestion row | |
| Step 3: suggestion named by title, no number | |
| Step 4: tap skips the picker | |
| Step 5: photo lands in that conversation and arrives on the peer | |
| Step 6: App lock honoured | |
| Step 7: blocked chat falls back to the picker | |

## MSGR-27.13-IOS — monochrome accent and grey received bubbles, on device

**Status: PENDING.** AC6 names this on-device visual pass as a documented manual step, not a lane criterion. Nothing
below has been run on hardware yet; a blank field means not observed, never passed.

What is automated: TokensAppearanceTests / TokensRecvTests pin every token value and the WCAG matrix in both themes;
TokensSweepTests fails on a leftover blue / green hex or a raw colour outside Sources/MsgrDesign/Tokens*.swift;
AccentFadeRenderTests, RecvFadeRenderTests and VerifiedBadgeRenderTests sample the rendered fades, labels, timestamp and
seal in both themes; AccentFillLayoutTests / AccentSwitchLayoutTests pin that no size, padding or hit area moved; the
existing AppearanceUITests and the reduced-motion / press suites cover live switching and Reduce Motion.

What only this check shows: how the monochrome palette reads on a real display (OLED black levels, True Tone).

On an iPhone running iOS 17+ with a build of this commit, a registered account and a 1:1 conversation holding both sent
and received messages:

1. Settings → Appearance → Dark. A sent bubble and a primary button fade white (top-leading) to light grey
   (bottom-trailing) with near-black text; a received bubble fades mid grey to darker grey with a light-grey timestamp.
2. Settings → Appearance → Light, without relaunching. Sent bubbles and primary buttons turn graphite-to-black with white
   text; received bubbles turn pale grey with a dark-grey timestamp. Repeat with System while toggling the device's
   appearance in Control Centre.
3. Check the remaining accent surfaces in both themes: unread badges, the selected folder chip, a switch on, the active
   tab, a link, a reply quote inside a sent bubble, the verified seal on a verified contact's avatar (accent fade, check
   in the bubble ink, a ring in the screen background). No blue or green remains anywhere.
4. Turn on Settings → Accessibility → Motion → Reduce Motion, press and hold a primary button: it does not animate its
   1 pt growth.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 1: dark accent fade, labels and received bubbles | |
| Step 2: light palette applied live, System follows the device | |
| Step 3: every accent surface monochrome, verified seal correct | |
| Step 4: Reduce Motion suppresses the press growth | |

## MSGR-31.2-IOS — Camera warm start under 500 ms

**Status: PENDING.** The ticket names this timing as a documented manual step: the simulator has no camera and `swift
test` runs on macOS, so no automated proof can show a live frame. A blank field means not observed, never passed.

What is automated: CameraModelTests pins the session configuration the camera asks for on open (rear, 1×, Photo, once);
CameraUITests drives the chat list's Camera button, the sheet, the shutter, review and the denied state against the
DEBUG fixture device. What only this check shows: how fast the REAL `AVCaptureSession` shows its first frame on a second
open. The shell keeps ONE `LiveCameraCapture` for the process and leaves its input configured between opens (only the
session's running state stops on close), so a second open restarts a configured session instead of building one.

**Actions**

1. On a mid-range iPhone (for example an iPhone 13 or SE 3rd generation) running iOS 17+ with a build of this commit and a
   registered account, open the **Chats** tab and tap the header's **Camera** button. Allow camera access if asked, wait
   for the live viewfinder, then tap **Close camera**.
2. Without leaving the app (the same session), start a slow-motion screen recording from another device pointed at the
   phone — or the phone's own screen recording — and tap **Camera** again.
3. In the recording, count from the frame where the Camera button is touched to the first frame where the viewfinder
   shows live camera content (not the dark scene behind it). Repeat steps 2–3 three times.

**Expected observation**

- Every second-or-later open shows a live frame less than 500 ms after the tap (all three measurements).
- The camera opens on the rear lens with the 1× pill checked and Photo selected each time; nothing is added to Photos.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Tap → first live frame, three warm opens (ms) | |

## MSGR-31.12-IOS — QR codes decoded by the live camera

**Status: PENDING.** The simulator has no camera and `swift test` runs on macOS, so the live
`AVCaptureMetadataOutput` leg (QR only, on the camera's ONE session) has no automated proof. A blank field means not
observed, never passed.

What is automated: CameraModelQRTests pins arrival, de-duplication, clearing and stop-on-close over a scripted frame
source; CameraQRClassifierTests, CameraLinkConfirmTests and GroupInvitePreviewTests pin the classification, the link
confirmation (no provisioning request before Link) and the expired invite; CameraQRUITests drives every chip end to end
with the DEBUG fixture frame source (`-msgr-ui-test-camera qr-*`), including the expired invite (`qr-group-expired`).
The fixture frame source is fed a QR IMAGE of each code (`UITestCameraQRFrame`: Core Image renders it, `CIDetector`
reads it back; pinned by CameraQRFrameTests), so the chip comes from decoding a picture, not from a scripted string;
only the live `AVCaptureMetadataOutput` decoder stays manual. An expired invite's
410 is only observable through the join POST (`POST /groups/join/{linkId}`, the server has no non-joining lookup
route), so the preview first offers Join and drops it permanently once the 410 is seen. What only this check shows: that the real camera
decodes a printed / on-screen code and that the reader survives Flip and a warm reopen.

**Actions**

1. On an iPhone running iOS 17+ with a build of this commit and a registered account, open **Chats › Camera**.
2. Point the rear camera at a Linked devices QR code shown by the desktop-link mock (`scripts/provisioning-peer.sh`,
   docs/manual-tests.md "MSGR-7.3-IOS"). Note the chip, tap it, then tap **Cancel** on "Link this device?".
3. Point it at any https QR code (for example a website's). Note the chip; tap **Copy**; paste into Notes.
4. With that chip showing, tap the shutter.
5. Close the camera, reopen it, tap **Flip**, and point the front camera at the same https code.
6. (MSGR-11.218-IOS) With the chip showing, point the camera away from the code and keep it there.

**Expected observation**

- Step 2: "Link this desktop" appears above the zoom pills within about a second; VoiceOver (if on) says "QR code found:
  Link this desktop"; Cancel links nothing (the mock never receives an envelope).
- Step 3: the chip shows the code's text with Copy only; nothing opens in Safari; Notes pastes exactly that text.
- Step 4: the photo is taken and review opens; the chip is gone over review.
- Step 5: the chip appears again from the front camera after the reopen and Flip.
- Step 6: the chip stays while the code is in view and goes about 2 s after it leaves (`CameraModel.qrChipLinger`);
  pointing back at the code shows it again.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Steps 2–5 observed as expected (yes / no + note) | |

## MSGR-27.19-IOS — New-message Cancel button renders on one line

**Status: PENDING.** AC1 is observed on the iOS New message screen itself; this attended pass records that observation.
A blank field means not observed, never passed.

What is automated: SheetToolbarButtonLayoutTests offers every sheet toolbar title (Cancel, Create, Save through
`SheetToolbarButton`, and Find through the shared `SheetToolbarLabel`) the toolbar's narrow 44 pt width at 17 pt and
28 pt and asserts it lays out at exactly its unconstrained single-line size — a wrapped or hyphenated title is taller, a
truncated one narrower — while the 44 pt minimum hit target still holds. It runs in `swift test`, so in `make gate`.
What only this check shows: the width the real iOS toolbar proposes on a device.

**Actions**

1. On an iPhone (or simulator) running iOS 17+ with a build of this commit and a registered account, open the **Chats**
   tab and tap **New message** (the compose button, `chats-new-message`) to present the New message sheet.
2. Look at the toolbar's **Cancel** (top leading) and **Find** (top trailing).
3. Tap **Cancel**: the sheet closes.
4. Settings → Accessibility → Display & Text Size → Larger Text: turn on Larger Accessibility Sizes and drag to the
   largest size. Return to msgr and repeat steps 1–2.
5. Back at the default text size, open Chats → Edit folders → **Create folder** (and a folder's Edit sheet) and look at
   its **Cancel** and **Create** / **Save**.

**Expected observation**

- Steps 2 and 4: the full word "Cancel" on ONE line — no hyphen, no second line ("Can-" / "cel"), no ellipsis; "Find" is
  whole on one line beside it, and the two do not overlap.
- Step 3: Cancel stays tappable across the whole word and dismisses the sheet.
- Step 5: Cancel, Create and Save are each whole on one line.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 2: Cancel and Find whole on one line at the default size | |
| Step 3: Cancel dismisses the sheet | |
| Step 4: Cancel and Find whole on one line at the largest size | |
| Step 5: New folder sheet's Cancel / Create / Save on one line | |

## MSGR-33.4-IOS — Disband a group across devices

**Status: PENDING.** Live check of an admin disbanding a group from Group info, on a real msgr-server with MSGR-33.1-SERVER's
`DELETE /v1/groups/{id}`. A blank field means not observed, never passed.

What is automated: `GroupDisbandSendTests` (the real store over the route stub: ONE `DELETE /v1/groups/{id}`, then one
`groupDisband` per other device as an ordinary 1:1 envelope — the admin's linked device included, the sending device
never — then the ONE wipe removing the conversation, messages, attachment file and keys; a 403 or a network failure sends
and deletes nothing; a 404 wipes and sends nothing), `GroupInfoDisbandTests` (the alert's copy, Cancel calling nothing,
progress, the two failure texts), `GroupEndpointTests` and `GroupInfoUITests` (the row for an admin, none for a member).
What only this check shows: the relay's answers and the wipe arriving on other real devices.

**Actions**

1. Do steps 1–7 of "MSGR-4.2-IOS — register against a local server" on two simulators, **A** and **B**, both against the
   same live local server, each registered with its own test number. Optionally link a third device **C** to A's account
   (Settings › Linked devices, "MSGR-7.3-IOS — link via the desktop-link mock", or a msgr-desktop build).
2. On **A**: create the group `Disband check` and add **B** (the invite link of "MSGR-6.3-IOS — invite link with
   approval", Admin approval off, works). Send `before disband` in it from A and from B, and send one photo from B.
3. On **B**: open the group, tap the header (Group info) and scroll to the bottom.
4. On **A**: open Group info and scroll to the bottom. Tap **Disband group**.
5. On **A**: in the alert, tap **Cancel**. Then tap **Disband group** again and tap **Disband**.
6. Bring **B** (and **C**) to the foreground; wait for its connection (the socket reconnects within a minute).
7. On **B**: open Group info's bottom again (if B's screen is still open) and look at B's chat list. Read the server's
   request log and both Xcode consoles.
8. Repeat steps 2 and 4 with a new group, then stop the server and tap **Disband** in the alert.

**Expected observation**

- Step 3: B (a plain member) sees **Leave group** and NO **Disband group** row.
- Step 4: A (an admin) sees the destructive **Disband group** row below **Leave group**; the tap raises an alert titled
  **Disband Disband check?** with the message "This deletes the group and all of its messages and media from every
  member's devices. This can't be undone." and the buttons **Cancel** and a red **Disband**.
- Step 5: after Cancel nothing changes and the server log shows no request. After Disband a spinner shows on the row, then
  A returns to the chat list and the group (its messages and the photo) is gone from A's chat list; no 1:1 chat with B
  and no message request appears.
- Step 6/7: B's chat list loses the group — its messages, the photo and any notification of it — with no system row
  and no new 1:1 chat or message request from A; C (when linked) loses it too. A's device itself received no copy.
- The server log shows, in order: one `DELETE /v1/groups/<id>` answered 204, then `PUT /v1/messages/<B's aci>` (and
  `PUT /v1/messages/<A's aci>` only when C is linked), then B's `GET /v1/groups/<id>` answered 404. Neither console nor
  the log shows the group name, `before disband` or the photo.
- Step 8: A shows "Couldn't disband the group. Try again." under the screen's content and keeps the group with every
  message; no `PUT /v1/messages` follows. (A 403 — a non-admin — shows "Only admins can disband this group"; only the
  automated tests can reach it, since the row is admin-only.)

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS version | |
| Build (commit SHA) / server commit | |
| Step 3: no Disband group row for the member | |
| Step 4: row and exact alert copy for the admin | |
| Step 5: Cancel sent nothing; Disband returned to the chat list, group gone on A | |
| Step 6/7: group wiped on B (and C), no 1:1 chat or request | |
| Server log order: DELETE 204 → PUT /messages → B's GET 404 | |
| Step 8: offline failure text, nothing deleted | |

## MSGR-32.1-IOS — Fold and unfold an iPhone Duo mid-conversation

**Status: PENDING.** A size-class flip on a real foldable is observed only here; a blank field means not observed,
never passed.

What is automated: AdaptiveShellTests (app-hosted, `MsgrAppTests`) hosts the shell's adaptive root with a horizontal
size-class trait override and measures the 248 pt sidebar at regular and the tab bar at compact, then drives ONE hosted
shell compact → regular → compact with an open conversation and a draft and checks the same conversation, the
byte-identical draft and the same `ShellState` instance; DuoShellLayoutTests (MSGR-32.11-IOS, `swift test`) hosts the
shell at the unfolded Duo's 669 x 951 pt with a regular size class and measures the sidebar and the one 421 pt
content column, every sidebar row and the Hide sidebar button (each at least 44 pt, all inside 669 pt), collapses
and restores the sidebar with a real click, and shows the tab layout at the folded 466 x 678 pt compact; IPadShellUITests (the iPad UI pass, `make uitest-ipad`) taps
each sidebar destination on an iPad simulator; ShellStateTests and ConversationSessionDraftTests pin the state and
the session-draft rules on every `swift test`. What only this check shows: the system's own fold / unfold trait change on
the device, with a live call.

**Actions**

1. Use a real iPhone Duo, or the iPhone Duo simulator on iOS 27.2, with a build of this commit and a registered
   account that has at least one accepted 1:1 conversation. The simulator boots folded, on its 466 x 678 pt cover
   display; unfold it first with the Simulator's fold control, confirm the split view (the
   248 pt sidebar beside ONE content column filling the rest, about 421 pt; there is no detail column at this width
   while the sidebar is shown), tap Hide sidebar (`sidebar-toggle`) and confirm the content column plus the detail
   placeholder, tap Show sidebar, then fold it again before step 2. No UI test
   unfolds it: `simctl` cannot, which is why the Duo is not a UI-test destination.
2. Folded (the outer display): open that conversation from **Chats** and type a draft, for example
   `Meet at 7  — bring the keys` (two spaces after 7); do not send it.
3. Unfold the device (on the simulator, the Simulator's fold control again).
4. Fold it again (the same control).
5. Start a **Voice call** from that conversation and, once connected, repeat steps 2–4 with the call running (return
   to the conversation behind the call, type a draft, unfold, fold).

**Expected observation**

- Step 3: the split view — the 248 pt sidebar ("You" / "Profile and username", then Chats, Calls, Stories, Settings,
  Chats selected) beside the content column, which fills the remaining width — showing the SAME conversation with
  the SAME draft, character for character (both spaces kept).
- Step 4: the phone layout with the four-tab bar, Chats selected, the SAME conversation and the SAME draft.
- Step 5: the call stays connected through both flips (the duration keeps counting, audio never drops, the green
  active-call banner or the call screen stays up), and the conversation and draft are kept as in steps 3–4.
- At no point does the app relaunch, return to the chat list or show registration.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device (or simulator) + iOS version | |
| Build (commit SHA) | |
| Step 3: split view, same conversation and draft | |
| Step 4: tab bar, same conversation and draft | |
| Step 5: call stays connected across fold / unfold; conversation and draft kept | |

## MSGR-32.2-IOS — link a real iPad to a real phone

**Status: PENDING.** A real phone ↔ real iPad link against a live msgr-server is observed only here; a blank field means
not observed, never passed.

What is automated: NewDeviceProvisionerTests (the published vector, production-sealed bytes, every refusal),
DeviceLinkRouteTests (the socket's frames, 4408, `PUT /v1/devices/link`), DeviceLinkExchangeTests and
DeviceLinkFlowTests (nothing stored on a refused answer, store order, ready-for-initial-sync), LinkedPreKeyUploadTests
(prekeys under the linked device id through the shared setup) on every `swift test`; IPadLinkUITests (the iPad UI pass,
`make uitest-ipad`) shows the link screen over the DEBUG in-process stub. What only this check shows: a real QR scanned by
a real phone, the real relay and both devices' Keychains.

**Actions**

1. Start msgr-server locally (msgr-server `/run-relay-server`) and install builds of this commit, pointed at it, on a
   registered iPhone and a FRESH iPad (or an iPad simulator with the app deleted first).
2. On the iPad, confirm the first screen reads "Link this iPad to your phone" with a QR, three steps and the note.
3. Tap **Show a new code** and confirm the QR changes.
4. On the iPhone: **Settings › Privacy › Linked devices › Link new device**, and scan the iPad's QR.
5. Repeat on an account that already has 5 devices.

**Expected observation**

- Step 2: no registration or Restore from backup screen is reachable on the iPad.
- Step 4: the iPhone shows "Linked: iPad"; the iPad leaves the link screen for the split view, whose sidebar ends with
  "This iPad is a linked device. Messages are end-to-end encrypted." The server's device list shows a device id of 2-5.
- Step 5: the iPad shows "This account already has 5 linked devices" and a relaunch shows the link screen again.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: link screen, no registration | |
| Step 3: new QR | |
| Step 4: linked, split view with the footer, device id | |
| Step 5: device-limit copy, nothing stored | |

## MSGR-32.8-IOS — a phone unlinks a real linked iPad

**Status: PENDING.** A real phone unlinking a real linked iPad over a live msgr-server is observed only here; a blank field
means not observed, never passed.

What is automated: MessageSocketUnlinkTests (4403 is terminal, 4409 and every other end are not), DeliveryCoordinatorUnlinkTests,
CredentialRejectionTests, DeviceWipeTests (a real SQLCipher store, every Keychain item, the attachments and the caches),
DeviceUnlinkNoticeTests, DeviceUnlinkRejectionTests (the probe), UnlinkThisIPadTests (server first, then the same wipe),
PreKeySetupUnlinkTests, LinkedDevicesThisDeviceTests and DeviceWipeKeychainTests (the real Keychain, both access groups) on
`swift test` / the simulator run. What only this check shows: the real relay's 4403, the real idle sweep and a real
Keychain surviving a relaunch.

**Actions**

1. With msgr-server running locally, link an iPad to an iPhone (MSGR-32.2-IOS above) and send a message each way, so the
   iPad has a store, an attachment (send a photo) and a notification.
2. On the iPhone: **Settings › Privacy › Linked devices**, swipe the iPad row, **Unlink**. Watch the iPad.
3. Re-link the iPad, then on the iPad: **Settings › Linked devices › Unlink this iPad**, **Cancel**; then again, **Unlink**.
4. Re-link, put the iPad in airplane mode, **Unlink this iPad › Unlink**; turn it back on and retry.
5. Re-link and let the iPad sit in the background; unlink it from the phone; open the iPad (no live socket, so no 4403).
6. Force-quit the iPad app while its unlink is erasing (hard to time: kill it right after tapping **Unlink**), relaunch.

**Expected observation**

- Step 2: the iPad leaves its split view for "Link this iPad to your phone" with no message, photo, notification or
  Keychain item left (link it again and confirm none of the old chats or photos come back).
- Step 3: Cancel sends nothing; Unlink erases and shows the link screen.
- Step 4: offline, the iPad shows "Couldn't unlink this iPad. Try again." and keeps everything; online it unlinks.
- Step 5: the iPad's first request is answered 401, its one `GET /v1/devices` probe is answered 401, and it erases the same way.
- Step 6: the link screen shows after relaunch and nothing of the old account is left.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: phone unlinks the iPad, iPad erased | |
| Step 3: Cancel, then Unlink | |
| Step 4: offline notice, then success | |
| Step 5: 401 + probe, erased | |
| Step 6: interrupted wipe finished at launch | |

## MSGR-32.13-IOS — a linked iPad imports its phone's chats (real phone, real iPad)

**Status: PENDING.** The real two-device import against a live msgr-server is observed only here; a blank field means
not observed, never passed. Nothing in the automated proof is a real phone or a real iPad.

What is automated: LinkedStateImportFlowTests (both processors, real LibSignalClient sessions, stubbed relay),
LinkedStateImporterOrderTests / LinkedStateImportStoreTests (shuffled, duplicated, interrupted, merged, rolled back),
LinkedStateImportPrivacyTests, InitialSyncModelTests / InitialSyncWiringTests (request, timer, stop, completion) on every
`swift test`; IPadInitialSyncUITests (`make uitest-ipad`) over the DEBUG in-process phone. What only this check shows:
the real phone answering, both Keychains and databases, and the real relay's 409 for the iPad's request.

**Actions**

1. Link a FRESH iPad to a registered iPhone that has contacts, a group, a pinned chat, a blocked message request and a
   non-default Privacy setting (e.g. Read receipts off), as in MSGR-32.2-IOS.
2. Keep the iPhone unlocked, online and in the foreground. On the iPad, watch the first screen after linking.
3. Repeat from a fresh link with the iPhone in airplane mode for two minutes, then back online; then once more with the
   iPad sent to the background during the wait.
4. After completion, open the iPad's Privacy screen, then change one toggle on the iPhone.

**Expected observation**

- Step 2: "Syncing with your phone" covers the whole split view (sidebar included) until the import finishes, then the
  chats, group and Note to Self are listed; the blocked request is not. Names and avatars fill in shortly afterwards.
- Step 3: the overlay stays up while the phone is unreachable and the import completes after it returns (a re-request
  goes out after about 60 s); backgrounding and returning continues the wait rather than restarting a finished import.
- Step 4: the iPad's Privacy toggles equal the iPhone's (Read receipts off), the iPad's per-device settings (App lock,
  Block screenshots) are unchanged, and the later change on the iPhone reaches the iPad through MSGR-7.5-IOS account
  state. The iPad sends no discoverability change to the server.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: overlay over the split view, then the imported chats | |
| Step 3: phone offline, re-request, background / foreground | |
| Step 4: privacy toggles imported, per-device settings kept, no echo | |

## MSGR-32.4-IOS — phone and linked iPad account state, both ways (real phone, real iPad, real relay)

**Status: PENDING.** The real two-device pass against a live msgr-server is observed only here; a blank field means not
observed, never passed. Nothing in the automated proof is a real phone, a real iPad or the real relay.

What is automated: LinkedSyncTargetsTests, LinkedAccountStateConsumerTests, LinkedAccountStateProducerTests,
LinkedAccountStateLeakTests, AccountStateChannelTests, LinkedAccountStateWiringTests and
LinkedConversationLiveUpdateTests on every `swift test`; LinkedAccountStateUITests (`make uitest-run`, `make
uitest-ipad`) over the DEBUG in-process phone; `scripts/account-state-red-proof.sh`. What only this check shows: the
real relay accepting an own-aci `sync` batch from a LINKED device and answering a batch that misses a live device with
the one 409 the iPad learns from (the unproven assumption behind the iPad's targets).

**Actions**

1. Link a fresh iPad to a registered iPhone (MSGR-32.2-IOS) and wait for the initial sync (MSGR-32.13-IOS) to finish.
2. On the iPhone: send a text, react, edit, pin, change a disappearing timer, read a chat, block and unblock a contact,
   Delete for me, create a folder, flip a Privacy toggle and set a nickname.
3. On the iPad: do each of the same, then check the iPhone.
4. Link a second iPad, then repeat one change from the first iPad.
5. On the iPad, force-quit before the initial sync completes (airplane mode), create a folder, reconnect.

**Expected observation**

- Step 2: each change appears on the iPad within seconds; a sent text shows on the sent side and an edit changes the
  open bubble in place.
- Step 3: each change appears on the iPhone; no message content appears in Console.app on either device.
- Step 4: the change reaches both the iPhone and the second iPad (the first iPad's first send takes one 409 retry).
- Step 5: nothing is published from the iPad until its initial sync completes; the folder is then sent once.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: phone -> iPad, every category | |
| Step 3: iPad -> phone, every category | |
| Step 4: the relay's 409 and the second iPad | |
| Step 5: nothing published before initial sync completed | |

## MSGR-32.12-IOS — the Chats split view on an iPad and an unfolded iPhone Duo

**Status: PENDING.** The split view on a physical iPad and an unfolded Duo is observed only here; a blank field means
not observed, never passed.

What is automated: ChatListCountsTests, ChatListSidebarFoldersTests, ShellStateSplitTests, ConversationStyleColumnTests
and the style / token suites on every `swift test`; SplitChatsHostTests (the production `SplitShellView` hosted in an
AppKit window over a seeded store: per-chat drafts, the request banner, the Folders rows, Chat info); SplitChatsShellTests
(app-hosted at a literal regular trait: folders, the New folder and New message sheets, Chat info, the linked footer);
IPadChatSelectionUITests (the iPad UI pass, `make uitest-ipad`: real taps select a chat in the conversation column and
set the row's selected trait); ChatListUITests and ConversationUITests (compact, unchanged). What only this check shows:
real touch, the system keyboard and the physical fold on devices.

**Actions**

1. Use a real iPad (or the iPad Pro 11-inch simulator on iOS 26.0) and an unfolded iPhone Duo (or its iOS 27 simulator),
   each with a build of this commit and an account holding at least three folders (for example Work, Family, Friends),
   a pending message request and chats in more than one folder.
2. Sidebar: below Chats, Calls, Stories and Settings read the **Folders** section — All chats, each folder, Unread, each
   with its count — then the dashed **New folder** row, and (iPad only) the linked-device line pinned at the bottom.
3. Tap **Work**: the list's title becomes "Work" and only Work's chats are listed; tap **All chats** to return.
4. Tap a chat row: that chat opens in the column beside the list and its row is highlighted. Type a draft in it, for
   example `I can cover Thursday if`, without sending; tap a second chat, read the first chat's row, then tap the first
   chat again.
5. Tap the 44 pt **Chat info** button in the conversation header, then go back from the info screen.
6. Tap **New message** (the pencil in the list header) and **New folder** (the sidebar's dashed row): each opens its
   existing sheet. Cancel both.
7. With a pending request: the "1 message request / Accept, block or report first" banner sits above the rows; tap it
   and open the request.
8. Fold the Duo (or rotate / Split View an iPad into a compact width): the phone layout shows the chat list and the
   conversation exactly as before this change (tab bar, Camera and More options in the list header, the Back button in
   the conversation).

**Expected observation**

- Step 2: counts match what each folder lists; the footer appears on the iPad only, not on the unfolded Duo.
- Step 3: the title reads the folder's name, truncating with an ellipsis for a long one; the request banner is gone
  from a folder's list.
- Step 4: the open chat's header shows the avatar, name and subtitle with Video call, Voice call and Chat info (no Back
  button); bubbles are no wider than 460 pt; the first chat's row reads "Draft: I can cover Thursday if" while the second
  chat is open, and the draft is back, character for character, when the first chat is chosen again.
- Step 5: the chat's contact profile (Group info for a group) opens in the conversation column — not inside the list
  column — and Back returns to the chat.
- Step 6: the New message and New folder sheets are the same ones the phone layout opens.
- Step 7: the Message requests list opens inside the chat list column; opening the request shows its Accept / Block /
  Report panel in the conversation column.
- Step 8: nothing in the compact layout changed.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: Folders section, counts, footer on iPad only | |
| Step 3: Work retitles and filters the list | |
| Step 4: selected row, column placement, draft kept per chat, "Draft: …" preview | |
| Step 5: Chat info in the conversation column | |
| Step 6: New message and New folder sheets | |
| Step 7: request banner above the rows, request opens | |
| Step 8: compact layout unchanged | |

## MSGR-32.5-IOS — the group and contact info inspector, rotated and resized on a real iPad

**Status: PENDING.** A real rotation, Split View / Stage Manager resize and touch on a physical iPad are observed only
here; a blank field means not observed, never passed. (Step 5 of MSGR-32.12-IOS's section above is replaced by this one
wherever the window is at least 904 pt wide: Chat info is the inspector there, the pushed screen below that.)

What is automated: TokensInspectorTests, SidebarStyleInspectorTests (the 904 pt rule), ShellStateInspectorTests,
GroupInfoMuteTests, GroupInfoInspectorPresenterTests, ConversationInspectorStyleTests and ConversationInspectorRenderTests
on every `swift test`; ChatInfoInspectorHostTests (the production shell in an AppKit window: measured 360 / 320 pt
frames, the sidebar going and returning, the push kept at 834 pt, the size-class flip); ChatInfoInspectorFlipTests
(app-hosted `window.traitOverrides` regular -> compact, the proof of record for the flip); IPadInspectorUITests (the iPad
UI pass, `make uitest-ipad`, landscape); GroupInfoUITests and ContactProfileUITests (compact, unchanged).
`scripts/group-inspector-red-proof.sh` proves each turns red on its reverted behavior. What only this check shows: a
real rotation, a real Split View resize and touch.

**Actions**

1. Use a real iPad (or the iPad Pro 11-inch simulator on iOS 26.0) with a build of this commit and an account holding a
   group you administer and at least one 1:1 chat.
2. Landscape, sidebar shown: open the group, tap **Chat info** in the conversation header.
3. Read the layout, tap **Mute** in the inspector, then tap **Hide chat info** (the header button, now filled).
4. Reopen it and tap **Close group info**. Repeat the open on the 1:1 chat (**Close contact info**).
5. With the group's inspector open, rotate to portrait (834 pt on an iPad Pro 11-inch).
6. Rotate back to landscape. Then, with the inspector open, drag the iPad into a Split View / Stage Manager width that is
   compact (a third of the screen) and tap the screen's **Back** button.
7. In landscape, hide the sidebar first (**Hide sidebar**), open the inspector, close it.

**Expected observation**

- Step 2: a 360 pt panel on the trailing edge titled "Group info"; the chat list narrows to 320 pt, the sidebar is gone
  and the conversation (header, messages, composer) stays visible beside it; the header shows Video call and **Hide chat
  info** only.
- Step 3: the Mute tile reads "Muted" on the filled fade; Hide chat info closes the panel and the sidebar and the 340 pt
  list return.
- Step 4: Close hides it the same way; the contact's panel is titled "Contact info" with no Back row of its own.
- Step 5: 834 pt cannot hold the panel (320 + 360 leaves the conversation 154 pt): the info becomes the pushed screen with
  its Back, and the chat list is 340 pt again. Step 6 (first half): rotating back shows the panel again.
- Step 6 (second half): the conversation is shown and the group's info is the pushed screen, not lost; Back returns to
  the conversation.
- Step 7: closing the inspector leaves the sidebar hidden, as it was.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: 360 pt panel, list 320 pt, sidebar gone, conversation visible | |
| Step 3: Mute reads "Muted"; Hide chat info restores the layout | |
| Step 4: Close group info / Close contact info | |
| Step 5: portrait falls back to the pushed screen | |
| Step 6: compact flip keeps the info; Back returns to the conversation | |
| Step 7: a hidden sidebar stays hidden | |

## MSGR-32.3-IOS — the Chats split view with a real hardware keyboard

**Status: PENDING.** What a real keyboard, the system shortcut overlay and a pointer show on a physical iPad is observed
only here; a blank field means not observed, never passed.

What is automated: ChatListKeyboardShortcutTests, ComposerReturnKeyTests, HardwareKeyboardMonitorTests and
UITestHardwareKeyboardTests on every `swift test`; SplitChatsKeyboardTests (the production views hosted in an AppKit
window: the four shortcut actions, the tooltip string, the ⌘F chip and "Return to send" hint frames, the hint following the
keyboard signal, none on the compact screen); SplitChatsKeyCommandsTests (app-hosted at a literal regular trait: the
`UIKeyCommand`s the overlay lists); IPadKeyboardShortcutsUITests (`make uitest-ipad`: ⌘[ and ⌘] as hardware key events on
the iPad Pro 11-inch simulator with the composer focused, the hint with the keyboard forced attached and detached, the ⌘F
chip). What only this check shows: XCUITest on the iOS 17.5 simulator (and on the iPad iOS 26.0 one `make uitest-ipad` uses) does not deliver letter shortcuts (⌘N, ⌘F) or an
unmodified Return / Shift-Return to the app, so those key events are observed only here; and the system overlay itself,
the pointer tooltip, the real keyboard connect / disconnect signal and input-method behaviour.

**Actions**

1. Use a real iPad with a Magic Keyboard or Bluetooth keyboard (and, for step 3, an iPad running iPadOS 26), a build of
   this commit, and an account with several chats.
2. Open Chats in the split view and hold **⌘** for a second.
3. Hover a pointer over the **New message** button in the chat list header and wait for the tooltip. On iPadOS 26 also
   open the menu bar and find the four commands.
4. Look at the search field and at the composer of an open chat. Press **⌘N**, then close the sheet; with the cursor in
   the composer press **⌘F**, type a name, then press **⌘]** and **⌘[**.
5. In a chat, type `hello` and press **Return**; type `one`, press **Shift-Return**, type `two`, then press **Return**.
   Press **Return** on an empty composer.
6. Disconnect the keyboard (switch it off or detach it), then reconnect it. Watch the composer while you do.
7. Fold an iPhone Duo (or narrow the iPad to a compact width) with a keyboard attached and press **Return** in a chat.
8. With an input method for Chinese, Japanese or Korean selected, type a few letters so a candidate is underlined and
   press **Return**.

**Expected observation**

- Step 2: the overlay lists **New message**, **Search**, **Previous chat** and **Next chat** with ⌘N, ⌘F, ⌘[ and ⌘].
- Step 3: the tooltip reads "New message (⌘N)".
- Step 4: the search field ends in a small ⌘F chip; the composer ends in the muted "Return to send" hint inside its
  field. ⌘N opens New message; ⌘F moves the cursor to "Search on this device" even from the composer, and what is typed
  filters the list; ⌘] / ⌘[ choose the next / previous chat in the list and the conversation column shows it, stopping at
  the first and last rows.
- Step 5: Return sends "hello"; Shift-Return starts a new line, and Return sends the two-line message; Return on an empty
  composer does nothing (no blank line).
- Step 6: the hint disappears when the keyboard goes and returns when it comes back, and Return is a newline while it is
  gone.
- Step 7: compact width shows no hint and Return inserts a newline, exactly as before this change.
- Step 8: KNOWN LIMITATION — SwiftUI exposes no marked-text state, so Return may send the message instead of confirming
  the candidate. Record what happens.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iPadOS version / keyboard | |
| Build (commit SHA) | |
| Step 2: overlay lists the four commands | |
| Step 3: tooltip text (and iPadOS 26 menu bar) | |
| Step 4: chip, hint, ⌘N, ⌘F from the composer, ⌘[ / ⌘] and the ends | |
| Step 5: Return, Shift-Return, empty Return | |
| Step 6: hint follows connect / disconnect | |
| Step 7: compact unchanged | |
| Step 8: Return with marked text | |

## MSGR-32.9-IOS — resize a live call between regular and compact width

**Status: PENDING.** A real Split View, Stage Manager or foldable size-class flip during a call is observed only here
(XCUITest cannot script one on a full-screen iPad Pro); a blank field means not observed, never passed.

What is automated: CallScreenRegularTests (app-hosted, `MsgrAppTests`) hosts the call screen with a horizontal size-class
trait override and measures the header, the two equal tiles and the floating bar at regular width, and
CallScreenFlipTests drives ONE hosted call regular → compact → regular over a counting fake session and checks the same
`CallModel` and zero session calls (no reconnect, no renegotiation, no camera restart); IPadCallUITests (the iPad UI pass, `make uitest-ipad`) taps
Back to chat into the return-to-call bar inside the split view; CallStyleTests and CallRegularScreenRenderTests pin
the values on every `swift test`. What only this check shows: the system's own resize with a live relayed call, real
audio and real video renderers (a flip re-creates the renderer views, so a one-frame flash is possible).

**Actions**

1. Use an iPad (or the iPad simulator) with a build of this commit, a registered account with an accepted 1:1
   conversation, and a second device to answer.
2. Start a **Video call**, answer it, and confirm the regular call screen at full screen (step 3 below).
3. Drag the app into **Split View** (or narrow its window in **Stage Manager**) until the call screen shows the
   phone layout; widen it back to full screen. Repeat twice.
4. Tap **Back to chat**, then the green bar, then **Leave call**.
5. On an iPhone Duo (or its iOS 27 simulator), repeat step 3 by folding and unfolding during the call.

**Expected observation**

- Step 2: the header (**Back to chat**, the name, "End-to-end encrypted · <duration>"), two equal tiles side by side
  (the peer's video, my camera), and the floating "Call controls" bar with Mute, Camera, More and **Leave call**.
- Step 3: the phone call screen at the narrow size and the regular one at the wide size; throughout, the duration keeps
  counting, audio never drops, the camera stays on and the other device sees no reconnect, mute change or camera restart.
- Step 4: Back to chat shows the return-to-call bar above the split view; the bar returns to the same call; Leave call
  ends it on both devices.
- Step 5: the same as step 3.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: regular layout and labels | |
| Step 3: flips, duration / audio / camera uninterrupted | |
| Step 4: Back to chat, bar, return, Leave call | |
| Step 5: fold / unfold | |

## MSGR-33.10-IOS — Require screenshot blocking, and the locked chat

**Status: PENDING.** Live check of the screenshot requirement between two real devices (and, for a group, with
MSGR-33.2-SERVER's `blockScreenshotters` on the relay). A blank field means not observed, never passed.

What is automated: `ScreenshotPolicyVectorTests` (the doc's three vectors byte for byte), `ScreenshotPolicySendTests` /
`ScreenshotPolicyReceiveTests` (one policy to the peer, one `sentSync` to the own other device, later texts carrying the
field, newest-timestamp-per-direction, a text with the field relearning and one without never clearing),
`GroupScreenshotFlagManagerTests` and `GroupScreenshotFlagWireTests` (the PATCH body, a 403, a relay that returns no
field), `GroupInfoScreenshotPolicyTests` / `ContactProfileScreenshotPolicyTests` / `ConversationScreenshotLockTests` /
`ChatRowScreenshotLockTests` (the switches, the lock's truth table, the row), `ScreenshotLockNotificationTests` (the
extension's and the app's notification content) and `ScreenshotLockUITests` (the card, the row, "Turn on Block
screenshots" unlocking, on the iPhone 15 simulator). What only a real run shows: the two devices exchanging the policy,
the notification on a locked phone and the layout on an iPad and an iPhone Duo.

**Actions**

1. Do "MSGR-4.6-IOS — two-device text round trip" so devices **A** and **B** share a 1:1 chat. On **B**, open Settings ›
   Privacy and turn **Block screenshots** OFF.
2. On **A**: open the chat, tap the header, and turn on **Require screenshot blocking** (below Disappearing messages).
   Send `after the switch` from A.
3. On **B** (foreground, then again after locking the phone with the app in the background): look at the chat list row,
   open the chat, and look at the notification of a new message from A.
4. On **B**: in the locked chat tap **Turn on Block screenshots**.
5. On **A**: turn the switch off. On **B** turn **Block screenshots** OFF again.
6. Repeat 2–4 in a group: A (admin) turns **Require screenshot blocking** on in Group info's Permissions, B (a member)
   opens Group info and then the chat. B's switch is disabled with "Only admins can change this".
7. Open the locked chat on an iPad and on an iPhone Duo (both layouts).

**Expected observation**

- Step 2: B's chat list row keeps the name and avatar and reads **Locked: screenshots allowed** instead of the last
  message. Opening it shows the header and a centred card **Screenshots are allowed on this device** with
  "<A's name> only shares this chat with devices that block screenshots." and **Turn on Block screenshots**; no message
  and no composer.
- Step 3: the notification reads **New message** with no sender name and no text, and no notification at all appears for
  the policy itself.
- Step 4: Block screenshots turns on (Settings › Privacy reads On) and the messages and composer appear at once.
- Step 5: the chat is unlocked on B for good; with the switch off on A and B's setting off, nothing is locked.
- Step 6: the same card with "This group's admins only share it with devices that block screenshots."; in-chat search
  and Mentions return nothing while locked.
- Step 7: the card is centred under the header in both layouts.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) / server commit | |
| Step 2: row text, card copy, no message or composer | |
| Step 3: notification content on the locked phone | |
| Step 4: unlock at once, Privacy reads On | |
| Step 6: group copy, member's switch disabled | |
| Step 7: iPad and iPhone Duo layouts | |

## MSGR-33.16-IOS — the other side learns it is locked out (two real devices)

**Status: PENDING.** Attended only, NOT part of acceptance: the automated proof is `ScreenshotLockVectorTests`,
`ScreenshotLockSendTests`, `ScreenshotLockReceiveTests`, `ScreenshotLockEndToEndTests`, `MessageStoreScreenshotLockTests`,
`MsgrMigrationScreenshotLockTests`, `ConversationLockFeedbackTests`, `ConversationLockFeedbackLayoutTests`,
`ScreenshotLockFeedbackNotificationTests` and `ScreenshotLockWiringTests`. What only a real run shows: the report
crossing a real relay between two phones, and the banner on a real screen. A blank field means not observed.

**Actions**

1. Do "MSGR-4.6-IOS — two-device text round trip" so devices **A** and **B** share a 1:1 chat. On **B**, turn **Block
   screenshots** OFF (Settings › Privacy).
2. On **A**: open the chat, tap the header and turn on **Require screenshot blocking**. B's chat is now locked.
3. On **A** (chat open): look above the composer, then type and send `still here`.
4. On **B**: turn **Block screenshots** ON (the lock card's **Turn on Block screenshots** or Settings).
5. On **A**: look above the composer. Then repeat 2 and, with B's chat locked, force-quit and relaunch A.
6. If B has a second device **B2** (linked), lock both, unlock only B, then unlock B2.

**Expected observation**

- Step 3: A shows **<B's name> can't read this chat until they turn on Block screenshots.** in its own row above the
  composer; the composer is not covered or disabled and `still here` sends. No message row, unread badge or notification
  for the report on A.
- Step 4: the banner disappears on A (no row appears).
- Step 5: after relaunch the banner is still there while B is locked (nothing times out).
- Step 6: with B unlocked but B2 locked the banner stays; it goes once B2 unlocks.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) / server commit | |
| Step 3: banner copy and position, composer sends | |
| Step 4: banner gone | |
| Step 5: banner after relaunch | |
| Step 6: two devices | |

## MSGR-32.15-IOS — a linked iPad leaves account-level settings to the phone

**Status: PENDING.** A real linked iPad and an unfolded iPhone Duo are observed only here (a UI destination cannot be an
unfolded Duo; `make uitest-ipad` runs on the iPad Pro 11-inch simulator); a blank field means not observed, never passed.

What is automated: SettingsRowBuilderTests (every control in both modes, mode only — no size-class input),
LinkedBackupStatusModelTests, LinkedDevicesThisDeviceTests, PrivacySettingsModelTests, LinkedSettingsWiringTests and
LinkedSettingsSizeClassTests (the real screens hosted at compact and regular width) on every `swift test`, and
IPadSettingsSplitUITests' linked case on the iPad simulator (`-msgr-ui-test-keychain registered-linked`).
What only this check shows: a real linked iPad's own entry in the real account's device list, and the unfolded Duo
keeping every phone control. Change number and Delete account have no screen in the app yet: they are inert rows after
the Privacy Account section, present on the phone (Duo included) and absent on the iPad.

**Actions**

1. Link a real iPad to a real phone (the MSGR-32.2-IOS procedure). On the iPad open **Settings > Privacy**.
2. Scroll the Account section; open **Secure backups**, then **Linked devices**.
3. On the phone, open the same three screens, then unlink the iPad from **Linked devices** and reopen the iPad's
   **Linked devices** screen.
4. On an iPhone Duo (or its iOS 27 simulator) signed in as a phone, repeat step 2 folded (compact) and unfolded (regular).

**Expected observation**

- Step 2 (iPad): no **Registration lock PIN** row; **Secure backups** reads "Managed on your phone" and opens a read-only
  status with no key, no setup and no restore; **Linked devices** reads "This iPad" and opens one card with this iPad's
  name, "Linked <date>" and "Last active <relative>", with no Link new device button and no list.
- Step 3: the phone keeps the PIN row, recovery-key setup and the device list; after the unlink the iPad's card says it
  is no longer linked to the account.
- Step 4: every phone control is present at both widths.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: iPad rows and screens | |
| Step 3: phone rows; iPad after the unlink | |
| Step 4: Duo folded / unfolded | |

## MSGR-32.6-IOS — the New message form sheet with a hardware keyboard

**Status: PENDING.** A real iPad with a hardware keyboard, and an iPad running iPadOS 17, are observed only here; a
blank field means not observed, never passed.

What is automated: NewMessageSearchTests (the filter, Contacts / Results, the empty state verbatim),
NewMessageContactsTests, ChatListModelNewMessageTests, NewMessageSheetStyleTests and TokensNewMessageTests on every
`swift test`; SplitChatsShellTests (app-hosted: a pick clears the sheet and selects that chat); and
IPadNewMessageSheetUITests (`make uitest-ipad`: ⌘N, the measured 540 x 660 centred sheet over the unmoved chat list
column, the cancel shortcut by ⌘., Cancel, the pick into the conversation column, the empty state) on the iPadOS 26
simulator. A synthesized Escape never reaches the app's key commands on that simulator, so Escape itself is not
automated. What only this check shows: ⌘N and Escape from a real hardware keyboard, the sheet's look on iPadOS 17 (where `presentationSizing` does
not exist, so the system's default sheet wraps the same fixed 540 x 660 content), and Escape from a pushed screen.

**Actions**

1. Use an iPad with a hardware keyboard and a build of this commit, a registered account with several accepted 1:1
   chats (one with a known username), a group, a blocked chat and a message request. Open **Chats** at full screen.
2. Press **Command-N**. Read the sheet.
3. Type `zz`; clear it; type part of a contact's name, then part of a username without the "@".
4. Press **Escape**. Press **Command-N** again and tap **Cancel**.
5. Press **Command-N**, tap a contact.
6. Press **Command-N**, tap **Find by username**, then press **Escape**.
7. On an iPad running iPadOS 17, repeat steps 2 and 5. In Split View narrowed to compact width, tap the New message
   button.

**Expected observation**

- Step 2: a centred form sheet, smaller than the window, over the dimmed split view, titled **New message**, with
  **Cancel**, the "Name, username or number" field, the rows New group / Find by username / Find by phone number (each
  only where its capability exists), then **Contacts**: the accepted, unblocked 1:1 chats by name, no group, no Note to
  Self, no blocked chat, no request.
- Step 3: `zz` hides the action rows, relabels the list **Results** and reads "No contacts match. Search by exact
  username to reach someone new; they'll get a message request."; clearing it restores the rows; a name or username part
  filters the list, ignoring case and accents.
- Step 4: Escape closes the sheet; Cancel closes it.
- Step 5: the sheet closes and that chat is selected in the list and open in the conversation column.
- Step 6: Escape does NOT close the pushed screen (Back does); recorded as the known limit.
- Step 7: on iPadOS 17 the same content in the system's sheet (note its size); at compact width the full-screen sheet
  of the iPhone, unchanged.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) | |
| Step 2: sheet, rows, contacts | |
| Step 3: filter, empty state | |
| Step 4: Escape, Cancel | |
| Step 5: pick selects and opens the chat | |
| Step 6: Escape on a pushed screen | |
| Step 7: iPadOS 17 and compact width | |

## MSGR-31.8-IOS — Blur faces on a real device, with real faces

The automated passes prove the pixel pass and the detector on a macOS Vision run over a committed photo
(`CameraFaceDetectorTests`, `CameraEditFlattenerBlurTests`, `CameraSendBlurRoundTripTests`) and the screen on the
simulator with two SCRIPTED faces (`-msgr-ui-test-camera-faces two`, because the simulator's photo has no face). This
pass is the only one that runs Vision on iOS hardware with the live camera.

**Actions**

1. Use an iPhone with a build of this commit and two people willing to be photographed (or one person and a framed
   portrait). Open the chat list camera and take a photo with both faces in frame.
2. In the review tap **Blur faces** (the fourth button on the chip, ◐). Read the picture.
3. Drag across a patch of background; tap one of the dashed outlines; tap **Blur faces** again to put it away, then
   again to bring it back.
4. Tap **Crop and rotate**, pick **Square**, rotate once, put it away; tap **Draw** and draw a line across a face; tap
   **Add text**, type `Hi`, **Done**.
5. Pick a chat and **Send**. Open the photo on the receiving device. Check the sent photo's information (no location).
6. Repeat 1–2 with the phone in Airplane mode, then with a clip (Video mode).

**Expected observation**

- Step 2: within a moment each face is blurred beyond recognition inside a dashed, white outline set slightly outside
  it; the rest of the photo is sharp. Nothing is downloaded or sent (Airplane mode in step 6 behaves the same).
- Step 3: the dragged patch is blurred and outlined; a tapped area is un-blurred and its outline goes; putting the tool
  away hides the outlines and keeps the blur; bringing it back shows the same areas without a second detection.
- Step 4: the blur, line and text all survive the square crop and turn; the line and the text are sharp over the blur.
- Step 5: the receiver gets ONE photo carrying all four edits and no location or camera metadata.
- Step 6: with a clip there is no Blur faces (nor Crop and rotate or Draw) — only **Add text**.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 2: both faces blurred, outlines | |
| Step 3: drag adds, tap removes, tool off / on | |
| Step 4: edits survive crop and turn | |
| Step 5: received photo, metadata | |
| Step 6: Airplane mode, clip | |

## MSGR-17.12-IOS — a conversation opens with its messages

**Status: PENDING.** A physical iPhone running iOS 26 is observed only here (the report was a TestFlight build of
2049b4d0; 9549fceb did not show it); a blank field means not observed, never passed.

Root cause (found on a device 2026-12-14, fixed on main by msgr-ios #290, 7732b52e): MSGR-34.2-IOS put each long
pause's day-and-time label beside its bubble as a second, optional child of the message list's `ForEach` element, so the
lazy stack's children no longer matched its rows one to one. On a long history (a 982-message chat with 50 labels) the
stack measured only its 1 pt sentinel, sized every child at 1 pt and realized none of them, so the list opened blank
until a composer tap forced a relayout. #290 makes each row ONE `VStack(spacing: 0)` holding the optional label and the
bubble; this ticket pins it and does not change it.

What is automated: ConversationInspectorHostTests (`swift test`: on the compact screen `ConversationInspectorHost`
returns the conversation unwrapped, and no `HStack` wraps it with the inspector off; the composer spans the compact
window; opening and closing the iPad inspector keeps the conversation's identity) and
ConversationOpenRegressionTests (app-hosted, real UIKit and `SecureContainer`, an 80-message history with time labels,
Block screenshots on and off, the composer never touched: the newest message is laid out inside the list's measured
frame). The simulator lays the same list out correctly, so it does NOT reproduce the blank, and the secure canvas is
composited only on hardware (a simulator or `XCUIScreen` capture of it is blank by design); this step is the proof.

**Actions**

1. Install a dev-signed build of this commit on a physical iPhone running iOS 26, as in "MSGR-4.8-IOS — block
   screenshots" step 1, with a 1:1 chat holding several hundred messages spread over days, so it carries many
   day-and-time labels.
2. Settings → **Privacy** → turn **Block screenshots** on.
3. From **Chats** open that 1:1 chat and do not touch the composer.
4. Go back, turn **Block screenshots** off, and repeat step 3.

**Expected observation**

- Steps 3 and 4: in both settings the newest messages are visible within one second of opening the chat, without
  touching the composer.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / device + iOS version | |
| Build (commit SHA) | |
| Step 3 (Block screenshots on): newest messages visible within 1 s | |
| Step 4 (Block screenshots off): newest messages visible within 1 s | |

## MSGR-33.7-IOS — the red "Allows screenshots" dot across two real devices

Needs MSGR-33.2-SERVER deployed on the relay (it stores `flagsCiphertext`), two accounts that already chat (each holds
the other's profile key), and one device per account. This pass is a POST-PUBLICATION observation: the local checks use
a stubbed relay and prove the cipher, the publish rules and the drawing, never the relay keeping an omitted flag.

1. On device A (the primary iPhone), Settings > Privacy: turn Block screenshots OFF. Within a few seconds device B's
   chat list row for A, B's conversation header, A's contact profile and B's Group info member list (a group both are
   in) show a red dot at the top-left corner of A's picture, labelled "Allows screenshots" for VoiceOver.
2. Turn Block screenshots back ON on A. B's dot disappears without B reopening any screen (foreground B once if the
   relay's refresh has not reached it; the dot follows the next profile fetch).
3. Kill and relaunch A with Block screenshots OFF: the flag is re-sent once at launch (the relay keeps it either way).
4. Link an iPad to A. On the iPad, change nothing and save a profile edit: B's dot for A is unchanged (a linked device
   never writes the flag; the relay keeps the stored value when `PUT /v1/profile` omits it).
5. No dot appears on a group's picture, on Note to Self, or on a contact who has not published a flag.

**Recorded evidence**

| Field | Recorded value |
|---|---|
| Date / operator / devices + iOS versions | |
| Build (commit SHA) / relay build | |
| Step 1: dot on all four surfaces after turning Block screenshots OFF | |
| Step 2: dot gone after turning it back ON | |
| Step 4: iPad profile save leaves the dot unchanged | |
