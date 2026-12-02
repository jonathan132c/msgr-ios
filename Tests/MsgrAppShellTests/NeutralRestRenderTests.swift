import Foundation
@testable import MsgrAppShell
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-27.12-IOS AC4: at rest, in both themes, a chat list row, a Settings row and the selected folder chip render
/// their PRE-change fills with no neutral fade — measured in the rendered pixels against the tokens they drew before
/// the ticket: the chat row has no fill of its own (the theme `background` shows through, flat), the Settings row is
/// flat `surface`, and the selected chip is still the ACCENT fade (`accent1` → `accent2`), never `neutral1` →
/// `neutral2`. These pins are green before and after the change; pointing any of the three at `neutralFade` turns them
/// red (the corners stop being one flat colour, or stop being the accent tones).
@MainActor
final class NeutralRestRenderTests: XCTestCase {
    func testAChatListRowAtRestKeepsTheFlatBackground() throws {
        let presenter = ChatRowPresenter(
            now: Date(timeIntervalSince1970: 1_791_385_200),
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US_POSIX")
        )
        let row = presenter.row(for: Self.readEntry)
        let size = CGSize(width: 390, height: ChatListStyle.rowHeight)
        for scheme in NeutralRender.schemes {
            let render = try AccentRender.draw(
                ConversationRowView(row: row, folders: [], onOpen: {}, onAssign: { _ in }), size: size, scheme: scheme
            )
            // The row's own frame, clear of the avatar (leading), the name / time (top) and the preview (bottom): its
            // trailing corners and the gap above the preview's end.
            let fill = CGRect(x: size.width - 60, y: 0, width: 60, height: size.height)
            try NeutralRender.assertFlat(render, in: fill, is: MsgrColor.background, "chat list row", scheme)
        }
    }

    func testASettingsRowAtRestKeepsTheFlatSurface() throws {
        let size = CGSize(width: 390, height: 400)
        for scheme in NeutralRender.schemes {
            let render = try AccentRender.draw(SettingsView(), size: size, scheme: scheme)
            // Right of the title and left of the chevron, the first run off the background is the first row (Profile).
            let row = try Self.firstRow(render, column: size.width - 60, scheme: scheme)
            let fill = CGRect(
                x: MsgrMetric.requestRowInset, y: row.lowerBound,
                width: size.width - 2 * MsgrMetric.requestRowInset, height: row.upperBound - row.lowerBound
            )
            XCTAssertGreaterThanOrEqual(fill.height, MsgrMetric.minHitTarget - AccentRender.slack, "\(fill)")
            try NeutralRender.assertFlat(
                render, in: fill, radius: MsgrMetric.requestRowCornerRadius, is: MsgrColor.surface, "Settings row",
                scheme
            )
        }
    }

    func testTheSelectedFolderChipAtRestKeepsTheAccentFade() throws {
        XCTAssertEqual(ChatListStyle.selectedChipFill, MsgrColor.accentFade)
        let chip = FolderChipLabel(title: "All chats", isSelected: true)
        for scheme in NeutralRender.schemes {
            let render = try NeutralRender.draw(chip, size: CGSize(width: 180, height: 80), scheme: scheme)
            let fill = try NeutralRender.componentBounds(render)
            XCTAssertEqual(fill.height, ChatListStyle.chipHeight, accuracy: AccentRender.slack, "\(fill)")
            try NeutralRender.assertFade(
                render, in: fill, radius: fill.height / 2, from: MsgrColor.accent1, to: MsgrColor.accent2,
                "selected chip", scheme
            )
        }
    }

    // MARK: Fixtures

    private static let readEntry = ChatListEntry(
        id: "c", kind: .direct, title: "Mara Okafor", unreadCount: 0, pinned: false, folderID: nil,
        lastMessageAt: nil, latestBody: "Call me when you're free", draft: nil, isMuted: false, isBlocked: false
    )

    /// The first vertical run (top-down, in `column`) at least 40 pt long of pixels that are NOT the theme background
    /// as drawn, whatever their fill: the first Settings row.
    private static func firstRow(
        _ render: AccentRender,
        column: CGFloat,
        scheme: ColorScheme
    ) throws -> Range<CGFloat> {
        let background = try AccentRender.swatch(MsgrColor.background, scheme)
        var start: CGFloat?
        for y in stride(from: CGFloat(0), to: render.size.height, by: 0.5) {
            let sample = render.rgb(at: CGPoint(x: column, y: y))
            let matches = sample.map { $0.distance(to: background) > 0.015 } ?? false
            if matches, start == nil {
                start = y
            } else if !matches, let first = start {
                if y - first >= 40 {
                    return first ..< y
                }
                start = nil
            }
        }
        throw NeutralRender.NothingDrawn()
    }
}
