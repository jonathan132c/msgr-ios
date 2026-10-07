// swift-tools-version: 6.0
// msgr-ios — the native iOS app for msgr, a Signal-style end-to-end-encrypted private messenger.
//
// One library per responsibility, a dependency graph that only points DOWN (Core ← Design ← AppShell),
// and no third-party UI frameworks. Every package also builds for macOS so `swift build` and
// `swift test` run on any Mac (and on the hosted CI runner) without a simulator; the app shell
// itself is an xcodegen-generated Xcode project (see project.yml + README).
import PackageDescription

let package = Package(
    name: "Msgr",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MsgrCore", targets: ["MsgrCore"]),
        .library(name: "MsgrDesign", targets: ["MsgrDesign"]),
        .library(name: "MsgrAppShell", targets: ["MsgrAppShell"]),
    ],
    targets: [
        // Pure value types and invariants (BuildInfo, DeviceName, later the protocol/session model). No dependencies.
        .target(name: "MsgrCore"),
        .testTarget(name: "MsgrCoreTests", dependencies: ["MsgrCore"]),

        // Design tokens (colors, type) as Swift constants.
        .target(name: "MsgrDesign", dependencies: ["MsgrCore"]),

        // The app shell: ShellView and, later, navigation + composition root.
        .target(name: "MsgrAppShell", dependencies: ["MsgrCore", "MsgrDesign"]),
    ]
)
