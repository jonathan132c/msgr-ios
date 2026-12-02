@testable import MsgrChatsFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-27.8-IOS AC3: Delete folder in the folder chip's menu is destructive TEXT on the menu card, so it renders in
/// the theme's FLAT `warn` — never the warn fade's tones — in both themes, measured in the rendered pixels: the reddest
/// pixel of the production card (the Delete folder glyph core) is the flat `warn` token as the same pipeline draws it
/// (`AccentRender.swatch`), and nearer it than either fade tone.
@MainActor
final class WarnFlatMenuRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)

    func testTheFolderMenusDeleteFolderItemIsTheFlatWarnInBothThemes() throws {
        let chip = CGRect(x: 80, y: 176, width: 72, height: 36)
        let menu = FolderChipMenu(
            folder: ChatFolder(id: "w", name: "Work", position: 0, chatCount: 6),
            chipFrame: chip,
            containerSize: Self.screen,
            isSelected: false,
            onEdit: {},
            onReorder: {},
            onDelete: {},
            onClose: {}
        )
        // The card: under the chip (whose blue ring stays above this region), 232 pt wide.
        let card = CGRect(
            x: FolderChipMenu.cardMinX(chipMinX: chip.minX, containerWidth: Self.screen.width),
            y: chip.maxY + ChatListStyle.folderMenuChipGap,
            width: ChatListStyle.folderMenuWidth,
            height: 260
        )
        for scheme in [ColorScheme.light, .dark] {
            let render = try AccentRender.draw(menu, size: Self.screen, scheme: scheme)
            let sample = try XCTUnwrap(render.reddest(in: card), "no menu card drawn (\(scheme))")
            try AccentRender.assertSample(sample, is: MsgrColor.warn, scheme, "Delete folder item")
            let flat = try AccentRender.swatch(MsgrColor.warn, scheme)
            for (tone, token) in [("warn1", MsgrColor.warn1), ("warn2", MsgrColor.warn2)] {
                let fadeTone = try AccentRender.swatch(token, scheme)
                XCTAssertLessThan(
                    sample.distance(to: flat), sample.distance(to: fadeTone),
                    "Delete folder in \(scheme) reads as the fade's \(tone) (\(fadeTone)), not the flat warn: \(sample)"
                )
            }
        }
    }
}
