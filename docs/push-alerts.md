# Generic remote message alerts

The upgraded app registers `alertNotifications: true` with its ordinary APNs
token. The matching relay can then send a visible generic `msgr` / `New message`
alert. iOS displays it without running the main app, opening the encrypted
database, or reading protected keys. Keys remain `WhenUnlockedThisDeviceOnly`.
No App Group, shared keychain or notification extension is needed for this
generic alert. Rich previews in a separate extension are outside this change.

The alert carries `msgr.remote-alert: true`. The app delegate passes that signal
to the production drain, which still decrypts, stores and acknowledges messages
but suppresses a second local banner for the duration of the drain. Silent
pushes and background socket delivery retain their local notification path.
Generic-alert taps open Chats once the authenticated tabs are available; local
notification taps still resolve the existing message's conversation.

The token request falls back to the legacy body if an older server rejects the
new capability. Deploy the server before distributing the new TestFlight build.
Until a phone installs and opens that build, it retains silent-only delivery.

Automated checks exercise real encrypted messages through the production drain,
the actual token-upload wire body, legacy fallback, duplicate suppression and
tap routing. These do not establish production APNs display on a physical phone.
Before declaring the release fixed, check the actual TestFlight build on a phone:

1. Grant notification permission and open msgr once to register its token.
2. Background it beyond the socket grace, lock the phone, then send a message
   from an authorized test account. Verify one generic alert appears.
3. Tap it, unlock and verify Chats opens and the message decrypts exactly once.
4. Repeat while unlocked on the Home Screen and after a user force-quit.
5. Verify receipt/typing traffic creates no visible message alert.

OS notification permission, Focus and system delivery policy still apply. Apple
does not guarantee delivery of silent background notifications:
[Pushing background updates](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app).
