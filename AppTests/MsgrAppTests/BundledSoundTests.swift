import CryptoKit
import Foundation
import XCTest

/// MSGR-20.7-IOS AC3: runs hosted in Msgr.app, so `Bundle.main` is the BUILT app. Every supplied sound copied into
/// App/Sounds/ must reach the bundle ROOT — where `UNNotificationSound(named:)` looks, also for an alert the
/// Notification Service Extension rewrites — byte-identical to the supplied file (no re-encode, no transcoding by the
/// build). A missing file is a bundling regression (the unwrap fails); a wrong digest is a corruption one.
final class BundledSoundTests: XCTestCase {
    private struct SuppliedSound {
        let name: String
        let ext: String
        let sha256: String
    }

    /// The supplied files and their SHA-256 digests, as the ticket pins them (docs/third-party.md: provenance).
    private static let sounds = [
        SuppliedSound(
            name: "notification", ext: "wav",
            sha256: "7323c6ced9605a9b8a406cd088550d06d1a39dc8d37c9abfe52b536482468ad5"
        ),
        SuppliedSound(
            name: "message_incoming", ext: "mp3",
            sha256: "a5bff45cc4ce9af02afc9a0eb3c9b70fa1b5c31b8f686d5483fb43ffb9440f91"
        ),
        SuppliedSound(
            name: "message_outgoing", ext: "wav",
            sha256: "551c9e9a322d29efb24582b7465d8c5605338bd263d5c84eb93c148cf0648d48"
        ),
    ]

    func testEverySuppliedSoundIsAtTheBundleRootWithItsPinnedDigest() throws {
        let root = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
        for sound in Self.sounds {
            let file = "\(sound.name).\(sound.ext)"
            let url = try XCTUnwrap(
                Bundle.main.url(forResource: sound.name, withExtension: sound.ext),
                "\(file) is not bundled in Msgr.app"
            )
            XCTAssertEqual(
                url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath(), root,
                "\(file) must sit at the bundle root, not in a subdirectory"
            )
            let digest = try SHA256.hash(data: Data(contentsOf: url))
                .map { String(format: "%02x", $0) }
                .joined()
            XCTAssertEqual(digest, sound.sha256, "\(file) is not byte-identical to the supplied file")
        }
    }

    /// The name the notifier and the extension use resolves at the bundle root.
    func testTheNotificationSoundNameResolvesAtTheBundleRoot() {
        let path = Bundle.main.bundleURL.appendingPathComponent("notification.wav").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "notification.wav is not at Msgr.app's root")
    }
}
