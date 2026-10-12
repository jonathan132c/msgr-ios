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
- Screenshot / screen-recording blocking on the conversation screen is NOT expected yet: the screen is only registered
  as sensitive (`.msgrSensitiveScreen(.conversation)`); MSGR-4.8-IOS adds the block.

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
