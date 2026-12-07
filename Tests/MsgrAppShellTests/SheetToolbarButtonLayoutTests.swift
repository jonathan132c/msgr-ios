@testable import MsgrChatsFeature
import SwiftUI
import XCTest

/// MSGR-11.208-IOS: `SheetToolbarButton` (the New folder sheet's Cancel and Create / Save, the New message sheet's
/// Cancel) frames its label at the 44 pt minimum hit target, like the New message sheet's Find button beside it, so
/// `MsgrPressStyle`'s press fill and the tappable area cover the whole target, not just the text.
///
/// MSGR-27.19-IOS: offered the toolbar's narrow 44 pt width, that frame let the title wrap and hyphenate ("Can-" /
/// "cel"). The shared `SheetToolbarLabel` (every sheet toolbar title, Find included) must keep its title on one line,
/// whole: under the narrow proposal it lays out at exactly its unconstrained single-line size — a wrapped title is
/// taller, a truncated or compressed one narrower.
@MainActor
final class SheetToolbarButtonLayoutTests: XCTestCase {
    /// iOS's body size and a large Dynamic Type size: both make "Cancel" wider than the 44 pt proposal.
    private static let titleSizes: [CGFloat] = [17, 28]

    func testTheSheetToolbarButtonsMeetTheMinimumHitTarget() {
        for title in ["Cancel", "Create", "Save"] {
            let size = AccentRender.fittingSize(SheetToolbarButton(title: title, action: {}))
            XCTAssertGreaterThanOrEqual(size.height, ChatListStyle.minHitTarget, "\(title) height \(size.height)")
            XCTAssertGreaterThanOrEqual(size.width, ChatListStyle.minHitTarget, "\(title) width \(size.width)")
        }
    }

    func testTheSheetToolbarButtonTitlesLayOutOnOneLineUntruncated() {
        for title in ["Cancel", "Create", "Save"] {
            for pointSize in Self.titleSizes {
                assertSingleLine(SheetToolbarButton(title: title, action: {}), "\(title) @\(pointSize)", pointSize)
            }
        }
    }

    func testTheFindLabelLaysOutOnOneLineUntruncated() {
        for pointSize in Self.titleSizes {
            assertSingleLine(SheetToolbarLabel(title: "Find"), "Find @\(pointSize)", pointSize)
        }
    }

    func testTheCancelTitleIsWiderThanTheNarrowProposal() {
        // Guards the fixture itself: if "Cancel" fit in 44 pt, the single-line assertions would pin nothing.
        let ideal = Self.size(SheetToolbarButton(title: "Cancel", action: {}), width: nil, pointSize: 17)
        XCTAssertGreaterThan(ideal.width, ChatListStyle.minHitTarget, "Cancel ideal width \(ideal.width)")
    }

    private func assertSingleLine(
        _ view: some View,
        _ label: String,
        _ pointSize: CGFloat,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let ideal = Self.size(view, width: nil, pointSize: pointSize)
        let narrow = Self.size(view, width: ChatListStyle.minHitTarget, pointSize: pointSize)
        XCTAssertEqual(narrow.width, ideal.width, accuracy: 0.5, "\(label) width (truncated)", file: file, line: line)
        XCTAssertEqual(narrow.height, ideal.height, accuracy: 0.5, "\(label) height (wrapped)", file: file, line: line)
        let minimum = ChatListStyle.minHitTarget
        XCTAssertGreaterThanOrEqual(narrow.height, minimum, "\(label) height", file: file, line: line)
    }

    /// The view's size when its parent proposes `width` (nil: unconstrained, its single-line ideal).
    private static func size(_ view: some View, width: CGFloat?, pointSize: CGFloat) -> CGSize {
        NSHostingView(rootView: ProposalProbe(width: width) { view.font(.system(size: pointSize)) }).fittingSize
    }
}

/// Proposes exactly `width` to its one child and takes the child's answer as its own size, as a toolbar slot does.
private struct ProposalProbe: Layout {
    let width: CGFloat?

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void) {
        subviews.first?.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: nil)
        )
    }
}
