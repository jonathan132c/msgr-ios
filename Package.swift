// swift-tools-version: 6.0
// msgr-ios — the native iOS app for msgr, a Signal-style end-to-end-encrypted private messenger.
//
// One library per responsibility, a dependency graph that only points DOWN
// (Core ← {Design, API} ← AppShell), and no third-party UI frameworks. Every package also builds for
// macOS so `swift build` and `swift test` run on any Mac (and on the hosted CI runner) without a
// simulator; the app shell itself is an xcodegen-generated Xcode project (see project.yml + README).
// UI tests and app-hosted tests live only in project.yml, never here, so `swift test` stays simulator-free.
import PackageDescription

let package = Package(
    name: "Msgr",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MsgrCore", targets: ["MsgrCore"]),
        .library(name: "MsgrDesign", targets: ["MsgrDesign"]),
        .library(name: "MsgrAPI", targets: ["MsgrAPI"]),
        .library(name: "MsgrAppShell", targets: ["MsgrAppShell"]),
    ],
    targets: [
        // Pure value types and invariants (BuildInfo, DeviceName, later the protocol/session model). No dependencies.
        .target(name: "MsgrCore"),
        .testTarget(name: "MsgrCoreTests", dependencies: ["MsgrCore"]),

        // Design tokens (colors, type, sizes) as Swift constants, plus the Dynamic Type font helper.
        .target(name: "MsgrDesign", dependencies: ["MsgrCore"]),

        // The HTTP client for the msgr server's /v1 wire contract: MsgrClient (one authenticated,
        // non-logging URLSession wrapper), the Codable wire types, typed MsgrAPIError, and the
        // https-only MSGR_BASE_URL launch check. Foundation only — no UI, so it sits beside MsgrDesign.
        .target(name: "MsgrAPI", dependencies: ["MsgrCore"]),
        .testTarget(name: "MsgrAPITests", dependencies: ["MsgrAPI"]),

        // The app shell: ShellView (the four-tab navigation) and the composition root.
        .target(name: "MsgrAppShell", dependencies: ["MsgrCore", "MsgrDesign", "MsgrAPI"]),
    ]
)
