# msgr-ios

The native iOS app for **msgr**, a Signal-style end-to-end-encrypted private messenger. Swift 6,
SwiftUI, Observation, Swift Concurrency; message cryptography via LibSignalClient (lands after M0).
No third-party UI frameworks. iPhone, iOS 17+.

## Layout

Swift packages, one per responsibility. Dependencies only point down.

| Package | Responsibility |
| --- | --- |
| `MsgrCore` | Pure value types and invariants (`BuildInfo`, `DeviceName`; later the session and contact model). No dependencies. |
| `MsgrDesign` | Design tokens as Swift constants: the `MsgrColor` palette, the `MsgrFont` family and face names (Bricolage Grotesque display, Hanken Grotesk body, JetBrains Mono mono) with the Dynamic Type helper `MsgrFont.scaled(_:size:)`, and `MsgrMetric` sizes. |
| `MsgrAPI` | The HTTP client for the server's `/v1` wire contract: `MsgrClient` (one authenticated, non-logging `URLSession` wrapper; HTTP Basic `<aci>.<deviceId>:<password>` on device-auth routes), the `Codable` wire types (ms-epoch `Int64` timestamps, base64 `Data`), typed `MsgrAPIError`, and the https-only `MSGR_BASE_URL` check. Depends on `MsgrCore` only. |
| `MsgrAppShell` | The app shell: `ShellView` (the four tabs Chats, Calls, Stories, Settings) and the composition root (`AppEnvironment`). |
| `App/` | `MsgrApp.swift`, the thin `@main` entry, and `Fonts/` (the OFL font files + licences, registered under `UIAppFonts`); the Xcode project is generated from `project.yml` (`make xcodeproj`) and never committed. |
| `AppTests/`, `UITests/` | App-hosted font tests and simulator UI tests; targets defined only in `project.yml` (`make uitest`), never in `Package.swift`, so `swift test` stays simulator-free. |

Every package also builds for macOS, so `swift build` / `swift test` run on any Mac with no simulator.

## The gate

```
make gate
```

That is THE gate: `swift build`, `swift test`, `swiftlint lint --strict`, `swiftformat --lint .`, then
`make plist-check` (regenerates `App/Info.plist` and asserts no `NSAllowsArbitraryLoads` / exception domains
and an `https://` `MSGR_BASE_URL`, plus the orientation list and build-number key the TestFlight upload
needs). Locally an absent tool is skipped, never failed — but a present tool's
failure fails the gate. CI (`.github/workflows/claude-quality-gate.yml`, `macos-latest`) runs
`swift build && swift test` and installs the tools so the lint, format and plist legs are required there.
`make uitest` runs the app-hosted and UI tests on an iOS 17 simulator (`SIMULATOR="iPhone 15" IOS_VERSION=17.5`
by default; install the runtime with `xcodebuild -downloadPlatform iOS -buildVersion 17.5`, or override both); it
is the gate's last leg and is never skipped — the shell and screen criteria live only there. `make format` rewrites
in place; `make xcodeproj` regenerates `Msgr.xcodeproj`.

The app's server root is the `MSGR_BASE_URL` build setting (project.yml), surfaced through Info.plist; a
non-`https` value is a fatal error at launch naming the key.

## Security posture

- All message content is end-to-end encrypted by LibSignalClient on the device; the server only ever
  sees ciphertext and routing metadata.
- Device credentials (identity keys, registration, auth tokens) live only in the Keychain with the
  `ThisDeviceOnly` accessibility class — never in UserDefaults, never in iCloud backups.
- The local database is encrypted at rest with a key held in the Keychain.
- Screenshots and screen recording are blocked on sensitive screens (conversations, linking, recovery).

Anything that weakens one of these is a security review, not a code review.
