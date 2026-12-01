@testable import MsgrAppShell
@testable import MsgrChatsFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.1-IOS: `MsgrPressStyle` neither tints nor dims its label, so a text-only button under it draws in the
/// primary text colour unless it sets the accent itself. The New folder sheet's Cancel and Create / Save, the New
/// message sheet's Cancel (all `SheetToolbarButton`) and the launch-unavailable screen's Try again
/// (`LaunchRetryButton`) must keep the accent the system button style gave them, in both themes (`AccentRender`).
@MainActor
final class PressStyleTextButtonAccentTests: XCTestCase {
    private static let schemes: [ColorScheme] = [.light, .dark]
    private static let size = CGSize(width: 160, height: 60)

    func testTheSheetToolbarButtonsDrawInTheAccent() throws {
        for title in ["Cancel", "Create", "Save"] {
            try assertAccent(SheetToolbarButton(title: title, action: {}), "sheet toolbar \(title)")
        }
    }

    func testTheLaunchRetryButtonDrawsInTheAccent() throws {
        try assertAccent(LaunchRetryButton(action: {}), "launch Try again")
    }

    private func assertAccent(_ button: some View, _ what: String) throws {
        for scheme in Self.schemes {
            let render = try AccentRender.draw(button.padding(8), size: Self.size, scheme: scheme)
            let glyph = render.mostSaturated(in: CGRect(origin: .zero, size: Self.size))
            try AccentRender.assertSample(glyph, is: MsgrColor.accent, scheme, what)
        }
    }
}
