// swift-tools-version: 6.0
// msgr-ios — the native iOS app for msgr, a Signal-style end-to-end-encrypted private messenger.
//
// One library per responsibility, a dependency graph that only points DOWN
// (Core ← {Design, API, Security} ← Registration ← AppShell), and no third-party UI frameworks. Every package also
// builds for macOS so `swift build` and `swift test` run on any Mac (and on the hosted CI runner) without a
// simulator; the app shell itself is an xcodegen-generated Xcode project (see project.yml + README).
// UI tests and app-hosted tests live only in project.yml, never here, so `swift test` stays simulator-free.
//
// LibSignalClient (the jonathan132c/libsignal-client-swift wrapper: Signal's unmodified Swift sources over a
// prebuilt SignalFfi.xcframework) is THE protocol implementation for the whole app and the only crypto
// dependency. Only MsgrRegistration links it today. Linking it puts the combined work under AGPL-3.0.
import PackageDescription

let package = Package(
    name: "Msgr",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MsgrCore", targets: ["MsgrCore"]),
        .library(name: "MsgrDesign", targets: ["MsgrDesign"]),
        .library(name: "MsgrAPI", targets: ["MsgrAPI"]),
        .library(name: "MsgrSecurity", targets: ["MsgrSecurity"]),
        .library(name: "MsgrRegistration", targets: ["MsgrRegistration"]),
        .library(name: "MsgrAppShell", targets: ["MsgrAppShell"]),
    ],
    dependencies: [
        // The wrapper tag equals the libsignal tag it was built from. Never add signalapp/libsignal directly: its
        // manifest lives at swift/Package.swift and links a locally cargo-built libsignal_ffi.
        .package(url: "https://github.com/jonathan132c/libsignal-client-swift", exact: "0.105.0"),
    ],
    targets: [
        // Pure value types and invariants (BuildInfo, DeviceName, E164, VerificationCode, RegistrationLockPin,
        // later the protocol/session model). No dependencies.
        .target(name: "MsgrCore"),
        .testTarget(name: "MsgrCoreTests", dependencies: ["MsgrCore"]),

        // Design tokens (colors, type, sizes) as Swift constants, plus the Dynamic Type font helper.
        .target(name: "MsgrDesign", dependencies: ["MsgrCore"]),

        // The HTTP client for the msgr server's /v1 wire contract: MsgrClient (one authenticated,
        // non-logging URLSession wrapper), the Codable wire types, typed MsgrAPIError, and the
        // https-only MSGR_BASE_URL launch check. Foundation only — no UI, so it sits beside MsgrDesign.
        .target(name: "MsgrAPI", dependencies: ["MsgrCore"]),
        .testTarget(name: "MsgrAPITests", dependencies: ["MsgrAPI"]),

        // The Keychain: MsgrKeychain (SecItem generic passwords, WhenUnlockedThisDeviceOnly, never synchronized),
        // the KeychainStoring protocol it shares with InMemoryKeychain, and the KeychainItem account names.
        // Foundation + Security only — no package dependencies, no logging.
        .target(name: "MsgrSecurity"),
        .testTarget(name: "MsgrSecurityTests", dependencies: ["MsgrSecurity"]),

        // Registration: the number → code → account state machine over MsgrClient, LibSignalClient key generation,
        // the device-name cipher, and the atomic credential store that decides launch routing. Pure logic, no
        // SwiftUI, so it builds and tests on macOS. The only target that links LibSignalClient.
        .target(
            name: "MsgrRegistration",
            dependencies: [
                "MsgrCore",
                "MsgrAPI",
                "MsgrSecurity",
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),
        .testTarget(
            name: "MsgrRegistrationTests",
            dependencies: [
                "MsgrRegistration",
                "MsgrSecurity",
                "MsgrAPI",
                "MsgrCore",
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),

        // The app shell: ShellView (launch router between registration and the four-tab navigation), the
        // registration screens, and the composition root.
        .target(
            name: "MsgrAppShell",
            dependencies: ["MsgrCore", "MsgrDesign", "MsgrAPI", "MsgrSecurity", "MsgrRegistration"]
        ),
    ]
)
