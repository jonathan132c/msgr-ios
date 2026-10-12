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
}
