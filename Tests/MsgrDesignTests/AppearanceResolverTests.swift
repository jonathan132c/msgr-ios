import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-25.4-IOS: the one resolved-appearance entry point. With no stored choice (fresh and upgraded installs alike)
/// the app follows the device (`nil`); a later stored Light / Dark choice overrides it through the same call.
final class AppearanceResolverTests: XCTestCase {
    func testDefaultChoiceIsSystem() {
        XCTAssertEqual(MsgrAppearanceChoice.default, .system)
    }

    func testSystemFollowsTheDevice() {
        XCTAssertNil(MsgrAppearance.resolvedScheme(for: .system))
    }

    func testLightAndDarkOverrideTheDevice() {
        XCTAssertEqual(MsgrAppearance.resolvedScheme(for: .light), .light)
        XCTAssertEqual(MsgrAppearance.resolvedScheme(for: .dark), .dark)
    }

    func testEnvironmentCarriesTheScheme() {
        XCTAssertEqual(MsgrAppearance.environment(.dark).colorScheme, .dark)
        XCTAssertEqual(MsgrAppearance.environment(.light).colorScheme, .light)
    }
}
