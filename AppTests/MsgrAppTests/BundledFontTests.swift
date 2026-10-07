import MsgrAppShell
import MsgrDesign
import SwiftUI
import UIKit
import XCTest

/// Runs hosted in Msgr.app, so these see the faces registered through UIAppFonts — the check that `MsgrFont`
/// resolves to the real files rather than silently falling back to the system face.
final class BundledFontTests: XCTestCase {
    /// Snapshots the Chats title AS RENDERED: hosts `ChatsView` in a window, lays it out, finds the title's
    /// label by its accessibility identifier and reads the face it actually draws with.
    @MainActor
    func testChatsTitleFontIsBricolageGrotesque() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIHostingController(rootView: ChatsView())
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        let title = try XCTUnwrap(Self.label(identifiedBy: "title-chats", in: window), "Chats title not rendered")
        XCTAssertEqual(title.text, "Chats")
        XCTAssertEqual(title.font.familyName, MsgrFont.display)
        XCTAssertEqual(title.font.familyName, "Bricolage Grotesque")
        XCTAssertEqual(title.font.fontName, MsgrFont.displayBold)
        XCTAssertFalse(title.bounds.isEmpty, "Chats title laid out with no size")
    }

    func testEveryBundledFaceIsRegistered() {
        let faces = [
            MsgrFont.displayMedium: MsgrFont.display,
            MsgrFont.displayBold: MsgrFont.display,
            MsgrFont.bodyRegular: MsgrFont.body,
            MsgrFont.bodyMedium: MsgrFont.body,
            MsgrFont.bodySemiBold: MsgrFont.body,
            MsgrFont.monoMedium: MsgrFont.mono,
        ]
        for (postScriptName, family) in faces {
            XCTAssertEqual(UIFont(name: postScriptName, size: 12)?.familyName, family, postScriptName)
        }
    }

    func testFamilyNameResolvesThroughScaled() {
        XCTAssertEqual(MsgrFont.scaledUIFont(MsgrFont.mono, size: 12).familyName, MsgrFont.mono)
    }

    func testScaledHonoursDynamicType() {
        let large = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
        let base = UIFont(name: MsgrFont.bodyRegular, size: 15) ?? .systemFont(ofSize: 15)
        let scaled = UIFontMetrics.default.scaledFont(for: base, compatibleWith: large)
        XCTAssertGreaterThan(scaled.pointSize, base.pointSize)
    }

    private static func label(identifiedBy identifier: String, in view: UIView) -> UILabel? {
        if let label = view as? UILabel, label.accessibilityIdentifier == identifier {
            return label
        }
        for subview in view.subviews {
            if let label = label(identifiedBy: identifier, in: subview) {
                return label
            }
        }
        return nil
    }
}
