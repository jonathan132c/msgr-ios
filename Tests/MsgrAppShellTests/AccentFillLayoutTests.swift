import Foundation
@testable import MsgrAppShell
@testable import MsgrChatsFeature
import MsgrDesign
@testable import MsgrSettingsFeature
import MsgrStorage
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-27.7-IOS AC6: swapping the flat accent for the fade changes no size, padding or hit area. Each component's
/// frame (what it occupies, and so where it takes taps) and its drawn fill are measured and asserted against the
/// values recorded before the change — the MsgrMetric sizes the pre-change components were built from, unchanged by
/// this ticket: the primary button 44 pt tall across its full width, the selected folder chip a 36 pt capsule in a
/// 44 pt hit area, the unread badge a 22 pt pill, the switch a 48 × 28 track in a 48 × 44 area, and the Post button
/// 48 pt tall with 22 pt side padding. The fill is found as the saturated pixels, so the same measurement held the
/// former flat green; a fill that grew (or a padding that moved) fails it.
@MainActor
final class AccentFillLayoutTests: XCTestCase {
    func testThePrimaryButtonKeepsItsFullWidth44PointFrameAndFill() throws {
        let button = PrimaryButton(title: "Continue", identifier: "primary", isEnabled: true) {}
        XCTAssertEqual(AccentRender.fittingSize(button, width: 350).height, 44, accuracy: AccentRender.slack)
        XCTAssertEqual(MsgrMetric.minHitTarget, 44)
        for scheme in [ColorScheme.light, .dark] {
            let render = try AccentRender.draw(button, size: CGSize(width: 350, height: 44), scheme: scheme)
            let fill = try XCTUnwrap(render.accentFillBounds(in: CGRect(x: 0, y: 0, width: 350, height: 44)))
            AccentRender.assertRect(fill, CGRect(x: 0, y: 0, width: 350, height: 44), "primary button fill (\(scheme))")
        }
    }

    func testTheSelectedFolderChipKeepsIts36PointCapsuleIn44PointHitArea() throws {
        let chip = FilterChip(title: "All", identifier: "chip-all", isSelected: true) {}
        let frame = AccentRender.fittingSize(chip)
        let title = AccentRender.fittingSize(Text("All").font(ChatListStyle.bodySemiBoldFont).lineLimit(1))
        XCTAssertEqual(frame.height, 44, accuracy: AccentRender.slack, "the chip's hit area is not 44 pt")
        XCTAssertEqual(frame.width, title.width + 2 * 16, accuracy: AccentRender.slack, "the chip's side padding moved")
        XCTAssertEqual(ChatListStyle.chipHeight, 36)
        XCTAssertEqual(ChatListStyle.chipHorizontalPadding, 16)
        let render = try AccentRender.draw(chip, size: frame, scheme: .dark)
        let fill = try XCTUnwrap(render.accentFillBounds(in: CGRect(origin: .zero, size: frame)))
        AccentRender.assertRect(fill, CGRect(x: 0, y: 4, width: frame.width, height: 36), "selected chip fill")
    }

    func testTheUnreadBadgeKeepsIts22PointPill() throws {
        let presenter = ChatRowPresenter(
            now: Date(timeIntervalSince1970: 1_791_385_200),
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US_POSIX")
        )
        let entry = ChatListEntry(
            id: "c", kind: .direct, title: "Mara Okafor", unreadCount: 2, pinned: false, folderID: nil,
            lastMessageAt: nil, latestBody: "Call me when you're free", draft: nil, isMuted: false, isBlocked: false
        )
        let row = ConversationRowView(row: presenter.row(for: entry), folders: [], onOpen: {}, onAssign: { _ in })
        let size = CGSize(width: 390, height: ChatListStyle.rowHeight)
        let render = try AccentRender.draw(row, size: size, scheme: .dark)
        let region = CGRect(x: 220, y: 31, width: 170, height: size.height - 31)
        // A low threshold keeps the pill's antialiased top and bottom rows (a circle meets its bounds at one point).
        let badge = try XCTUnwrap(render.accentFillBounds(in: region), "no badge drawn")
        XCTAssertEqual(badge.width, 22, accuracy: AccentRender.slack, "badge width: \(badge)")
        XCTAssertEqual(badge.height, 22, accuracy: AccentRender.slack, "badge height: \(badge)")
        XCTAssertEqual(
            badge.maxX,
            size.width - MsgrMetric.screenPadding,
            accuracy: AccentRender.slack,
            "badge trailing inset"
        )
        XCTAssertEqual(MsgrMetric.badgeSize, 22)
    }

    func testTheSwitchKeepsIts48By28TrackIn48By44HitArea() throws {
        let toggle = Toggle("Read receipts", isOn: .constant(true)).toggleStyle(MsgrSwitchToggleStyle())
        XCTAssertEqual(AccentRender.fittingSize(toggle, width: 350).height, 44, accuracy: AccentRender.slack)
        let render = try AccentRender.draw(toggle, size: CGSize(width: 350, height: 44), scheme: .dark)
        let track = try XCTUnwrap(render.accentFillBounds(in: CGRect(x: 0, y: 0, width: 350, height: 44)), "no track")
        AccentRender.assertRect(track, CGRect(x: 302, y: 8, width: 48, height: 28), "switch track")
        XCTAssertEqual(MsgrMetric.switchTrackWidth, 48)
        XCTAssertEqual(MsgrMetric.switchTrackHeight, 28)
    }

    func testThePostButtonKeepsIts48PointHeightAndSidePadding() throws {
        let model = StoryComposerModel(seams: StoryComposeSeams(post: { _ in }, groups: { [] })) {}
        _ = model.updateText("First story")
        let size = CGSize(width: 390, height: 844)
        let render = try AccentRender.draw(StoryComposerView(model: model), size: size, scheme: .dark)
        let region = CGRect(x: size.width / 2, y: size.height - 140, width: size.width / 2, height: 140)
        let post = try XCTUnwrap(render.accentFillBounds(in: region), "no Post button drawn")
        let metric = StoryComposerStyle.Metric.self
        let label = AccentRender.fittingSize(
            Text(StoryComposerPresenter.postButtonLabel(isPosting: false)).font(StoryComposerStyle.postFont)
        )
        XCTAssertEqual(post.height, 48, accuracy: AccentRender.slack, "Post height")
        XCTAssertEqual(
            post.width, label.width + metric.postGap + metric.postIconSize + 2 * 22, accuracy: AccentRender.slack,
            "Post width (22 pt side padding around the label and arrow)"
        )
        XCTAssertEqual(
            post.maxX,
            size.width - metric.canvasSideMargin,
            accuracy: AccentRender.slack,
            "Post trailing inset"
        )
        XCTAssertEqual(metric.postHeight, 48)
        XCTAssertEqual(metric.postPadding, 22)
    }
}
