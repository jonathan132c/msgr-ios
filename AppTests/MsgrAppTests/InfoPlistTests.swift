import Foundation
import XCTest

/// Runs hosted in Msgr.app, so it reads the Info.plist of the bundle that actually ships, not the generated source.
final class InfoPlistTests: XCTestCase {
    /// MSGR-11.17-IOS: App lock's LAContext evaluation offers Face ID only when the app states why it uses it.
    func testTheAppDeclaresAFaceIDUsageDescription() throws {
        let usage = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") as? String,
            "Msgr.app has no NSFaceIDUsageDescription; App lock would never offer Face ID"
        )
        XCTAssertFalse(usage.trimmingCharacters(in: .whitespaces).isEmpty)
        XCTAssertFalse(usage.contains("Signal"), "msgr must not use the Signal name")
    }

    /// MSGR-5.5-IOS: Add attachment's Camera and Record voice message crash on first use without these.
    func testTheAppDeclaresCameraAndMicrophoneUsageDescriptions() throws {
        for key in ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"] {
            let usage = try XCTUnwrap(
                Bundle.main.object(forInfoDictionaryKey: key) as? String,
                "Msgr.app has no \(key)"
            )
            XCTAssertFalse(usage.trimmingCharacters(in: .whitespaces).isEmpty, key)
            XCTAssertFalse(usage.contains("Signal"), "msgr must not use the Signal name")
        }
    }

    /// MSGR-9.7-IOS: BGTaskScheduler runs the daily secure backup only with the processing mode and registers only a
    /// permitted identifier.
    func testTheAppPermitsTheDailyBackupProcessingTask() throws {
        let modes = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(modes.contains("processing"), "UIBackgroundModes lacks processing")
        let permitted = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        )
        XCTAssertEqual(permitted, ["app.msgr.backup"])
    }

    /// MSGR-4.21-IOS: the app that ships embeds the Notification Service Extension, built as one, with the app's
    /// build number (App Store Connect rejects an extension whose version differs from its app's).
    func testTheAppEmbedsTheNotificationServiceExtension() throws {
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL, "Msgr.app has no PlugIns directory")
        let appex = try XCTUnwrap(
            Bundle(url: plugIns.appendingPathComponent("NotificationService.appex")),
            "Msgr.app does not embed NotificationService.appex"
        )
        let extensionInfo = try XCTUnwrap(appex.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])
        XCTAssertEqual(
            extensionInfo["NSExtensionPointIdentifier"] as? String,
            "com.apple.usernotifications.service"
        )
        XCTAssertEqual(appex.bundleIdentifier, "com.jonathanecole.msgr.NotificationService")
        XCTAssertEqual(
            appex.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
    }
}
