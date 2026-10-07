# msgr-ios

The native iOS app for **msgr**, a Signal-style end-to-end-encrypted private messenger. Swift 6,
SwiftUI, Observation, Swift Concurrency; message cryptography via LibSignalClient (lands after M0).
No third-party UI frameworks. iPhone, iOS 17+.

## Layout

Swift packages, one per responsibility. Dependencies only point down.

| Package | Responsibility |
| --- | --- |
| `MsgrCore` | Pure value types and invariants (`BuildInfo`, `DeviceName`; later the session and contact model). No dependencies. |
| `MsgrDesign` | Design tokens as Swift constants: the `MsgrColor` palette and the `MsgrFont` family names (Bricolage Grotesque display, Hanken Grotesk body, JetBrains Mono mono). |
| `MsgrAppShell` | The app shell: `ShellView`, and later navigation + the composition root. |
| `App/` | `MsgrApp.swift`, the thin `@main` entry; the Xcode project is generated from `project.yml` (`make xcodeproj`) and never committed. |

Every package also builds for macOS, so `swift build` / `swift test` run on any Mac with no simulator.

## The gate

```
make gate
```

That is THE gate: `swift build`, `swift test`, `swiftlint lint --strict`, `swiftformat --lint .`
(absent lint/format tools are skipped, never failed). CI runs `swift build && swift test` on
`macos-latest`. `make format` rewrites in place; `make xcodeproj` regenerates `Msgr.xcodeproj`.

## Security posture

- All message content is end-to-end encrypted by LibSignalClient on the device; the server only ever
  sees ciphertext and routing metadata.
- Device credentials (identity keys, registration, auth tokens) live only in the Keychain with the
  `ThisDeviceOnly` accessibility class — never in UserDefaults, never in iCloud backups.
- The local database is encrypted at rest with a key held in the Keychain.
- Screenshots and screen recording are blocked on sensitive screens (conversations, linking, recovery).

Anything that weakens one of these is a security review, not a code review.
