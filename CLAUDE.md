# msgr-ios

The native iOS (iPhone, iOS 17+) SwiftUI client for msgr, a Signal-style end-to-end-encrypted private messenger, built as a downward-only SwiftPM module stack (MsgrCore <- {MsgrDesign, MsgrAPI} <- MsgrAppShell) with a thin xcodegen-generated app target; currently at milestone M0 (foundations), with LibSignalClient-based cryptography to land after M0.

## Project Layout
```
msgr-ios/
├── Package.swift            # SwiftPM manifest: MsgrCore, MsgrDesign, MsgrAPI, MsgrAppShell libraries + MsgrCoreTests, MsgrAPITests; encodes the downward-only dependency graph
├── project.yml              # xcodegen manifest: app target (bundle id com.jonathanecole.msgr, iOS 17, Swift 6 strict concurrency, Info.plist keys, UIAppFonts, MSGR_BASE_URL) + MsgrAppTests/MsgrUITests
├── Makefile                 # build/test/lint/format/xcodeproj targets; `make gate` is THE gate
├── .swiftlint.yml           # SwiftLint rules (strict, force_unwrapping, line length 120/140)
├── .swiftformat             # SwiftFormat rules (Swift 6.0, indent 4, maxwidth 120, header strip)
├── .gitignore               # ignores .build, generated *.xcodeproj, App/Info.plist
├── App/                     # thin @main entry (MsgrApp.swift) that only shows ShellView; Fonts/ (OFL faces + licences); Info.plist is generated
├── AppTests/, UITests/      # app-hosted font tests + simulator UI tests (project.yml only; `make uitest`)
├── scripts/                 # check_info_plist.sh — the gate's ATS / MSGR_BASE_URL / TestFlight-upload-key assertion
├── Sources/
│   ├── MsgrCore/            # pure value types and invariants (BuildInfo, DeviceName); no dependencies
│   ├── MsgrDesign/          # design tokens: MsgrColor palette (hex source of truth), MsgrFont names + scaled(_:size:), MsgrMetric sizes
│   ├── MsgrAPI/             # MsgrClient (non-logging URLSession wrapper), wire Codable types, MsgrAPIError, MsgrBaseURL
│   └── MsgrAppShell/        # ShellView (four-tab TabView), placeholder tab screens, AppEnvironment composition root
├── Tests/
│   ├── MsgrCoreTests/       # XCTest suites for MsgrCore (BuildInfoTests, DeviceNameTests)
│   └── MsgrAPITests/        # XCTest suites for MsgrAPI over a stubbed URLProtocol (auth, error mapping, wire types, base URL)
└── docs/
    └── signal-blueprint.md  # Signal features/algorithms/protocol build guide used as the build reference
```

## Code Conventions
- One SwiftPM library target per responsibility, named Msgr<Area>; each new package documents its responsibility in Package.swift and README.
- Namespaces as caseless `public enum` holding `public static let` constants (BuildInfo, MsgrColor, MsgrFont).
- Validated value types use a failable `init?(_ raw:)` that normalizes input and returns nil on invalid; stored property `value`; conform to Equatable, Hashable, Sendable.
- Every public type has a `///` doc comment explaining why/what invariant it holds; M0 placeholders note what lands later.
- Tests are XCTest `final class <Type>Tests: XCTestCase` with `func test<Behavior>()` names, importing the module under test directly; invariants (limits, formats) are asserted explicitly.
- SwiftUI views are `public struct ... : View` with an explicit `public init() {}` when exported from a package.
- Formatting: 4-space indent, max width 120 (lint warn 120 / error 140), wrap arguments and collections before-first, no explicit `self`, file headers stripped; trailing commas allowed.
- No force unwrapping (SwiftLint opt-in force_unwrapping) and no implicitly unwrapped optionals; fatalError requires a message.
- Imports sorted alphabetically (e.g. `import MsgrAppShell` before `import SwiftUI`).
- Generated artifacts (Xcode project, Info.plist) are produced via `make xcodeproj` from project.yml, never edited by hand.

## Key Invariants — Never Break These
- Module dependencies only point DOWN: MsgrCore (no deps) <- {MsgrDesign, MsgrAPI} <- MsgrAppShell <- App; MsgrDesign and MsgrAPI never import each other. MsgrCore never imports SwiftUI or any other package module; enforced by Package.swift target dependencies.
- No third-party UI frameworks; message cryptography comes only from LibSignalClient (post-M0) — never a hand-rolled reimplementation of X3DH/PQXDH/Double Ratchet/Sesame.
- All message content is end-to-end encrypted on device by LibSignalClient; the server only ever sees ciphertext and routing metadata.
- Device credentials (identity keys, registration, auth tokens) live only in the Keychain with a ThisDeviceOnly accessibility class — never in UserDefaults, never in iCloud backups.
- The local database is encrypted at rest with a key held in the Keychain.
- Screenshots and screen recording are blocked on sensitive screens (conversations, linking, recovery). Anything weakening a security-posture rule is a security review, not a code review.
- Every package also builds for macOS (platforms iOS 17 / macOS 14) so `swift build` / `swift test` run on any Mac and on the hosted CI runner without a simulator.
- Msgr.xcodeproj and App/Info.plist are generated from project.yml by xcodegen and must never be committed or hand-edited; change project.yml instead.
- Design tokens: hex values in Sources/MsgrDesign/Tokens.swift are the design source of truth; nothing outside that file spells a color.
- BuildInfo.version is the single statement of the marketing version and must be a dotted numeric triple (pinned by BuildInfoTests).
- DeviceName is trimmed of surrounding whitespace, rejected (nil) when blank, and capped at DeviceName.maxLength = 50 characters (pinned by DeviceNameTests).
- App/MsgrApp.swift stays a thin @main entry that only shows ShellView.
- Swift 6 language mode with complete strict concurrency; public value types are Sendable.
- `make gate` is THE gate (swift build, swift test, swiftlint --strict, scripts/lint-selftest.sh proving that leg can fail, swiftformat --lint, plist-check); absent tools are skipped, never failed, but a present tool's failure fails the gate.
- CI is `.github/workflows/claude-quality-gate.yml` on macos-latest: `swift build && swift test`, then swiftlint --strict + its lint-selftest, swiftformat --lint and the Info.plist check as REQUIRED legs (CI installs the tools).
- MsgrAPI never logs a request/response body, an Authorization header or an aci-bearing URL; MSGR_BASE_URL must be https:// and ATS stays strict (no NSAllowsArbitraryLoads, no exception domains).
- UI and app-hosted test targets live only in project.yml, never Package.swift, so `swift test` stays simulator-free.
- Licensing: linking LibSignalClient puts the combined work under AGPL-3.0; 'Signal' name/branding must not be used (msgr has its own branding).

<!-- BEGIN gantry (generated inventory — kept in sync by /scaffold-bootstrap & /scaffold-update; do not hand-edit between these markers) -->

## Quality Gate
```bash
make gate   # swift build, swift test, then swiftlint --strict (+ its lint-selftest) and swiftformat --lint (skipped when absent)
```
Run `/quality-gate` to run the full gate automatically.

## Custom Skills
- `/quality-gate` — Use when checking that a change is ready to commit or ship: runs msgr-ios's gate (swift build, swift test, swiftlint --strict + lint-selftest, swiftformat --lint) via make gate.
- `/run-xcodeproj` — Use when regenerating the Xcode project (Msgr.xcodeproj) and App/Info.plist from project.yml with xcodegen.
- `/run-format` — Use when applying SwiftFormat to the whole tree (rewrites files in place).

## Custom Agents
- the `core-model-specialist` agent — Use when adding or changing a value type, invariant, or test in MsgrCore (DeviceName, BuildInfo, and later session/identity/contact types).
- the `design-tokens-specialist` agent — Use when changing a color, font, or other design token in MsgrDesign, or when someone needs a new token for a screen.
- the `app-shell-specialist` agent — Use when building or changing a SwiftUI screen, navigation, or the composition root in MsgrAppShell, or touching the @main entry in App/.
- the `build-gate-specialist` agent — Use when adding a SwiftPM target or dependency, changing Package.swift, project.yml, the Makefile gate, SwiftLint/SwiftFormat rules, .gitignore, or CI under .github/.
- the `security-posture-reviewer` agent — Use when a change touches keys, credentials, Keychain, encryption at rest, LibSignalClient integration, screen-capture blocking, or anything that might weaken msgr's security posture.

## Custom Workflows
- `/domain-review` — review the current diff across this project's domains, adversarially verify each finding, then run the quality gate.

## Flake Hunt
```bash
bash test/flake_hunt.sh '<gate command>' [N] [K]
```
Report-only: runs the gate N times (default 8) with K busy-loop CPU hogs alive (default: the core count), names every test row that was red in one run and green in another, and exits 0 either way.

Never assert on an asynchronous effect after a fixed sleep or right after the call that triggers it; wait on the effect's own signal (a promise the fake resolves, a pid exiting, a file appearing), bounded and named.

<!-- END gantry -->
