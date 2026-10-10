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
