import AppKit
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-11.166-IOS: the Stories footer under the Privacy screen's Stories switch is laid out like every other row
/// footer (MSGR-20.5-IOS's In-app sounds one) — the same caption face, wrapping, and `footerBottomPadding` of space
/// below it before the next row. Measured from the laid-out view at the artboard's 390 pt width, never from element
/// presence.
@MainActor
final class PrivacyStoriesFooterRenderTests: XCTestCase {
    private static let width: CGFloat = 390

    func testTheStoriesFooterKeepsTheRowFootersBottomPadding() {
        let footer = height(of: PrivacySettingsView.storiesFooter)
        let copy = height(of: Text("Share and view stories").font(footerFont))
        XCTAssertGreaterThan(copy, 0, "the footer copy did not lay out")
        XCTAssertEqual(
            footer - copy, PrivacySettingsStyle.footerBottomPadding, accuracy: 0.5,
            "the Stories footer leaves out the row footer's bottom padding"
        )
    }

    func testTheStoriesFooterIsLaidOutLikeTheInAppSoundsFooter() {
        let reference = PrivacyRowFooter(text: "Share and view stories", accessibilityIdentifier: "reference")
        XCTAssertEqual(height(of: PrivacySettingsView.storiesFooter), height(of: reference), accuracy: 0.5)
    }

    func testALongFooterWrapsOntoMoreLinesAtTheScreenWidth() {
        let long = String(repeating: "Share and view stories with the people you choose. ", count: 4)
        let oneLine = height(of: PrivacyRowFooter(text: "Share", accessibilityIdentifier: "short"))
        let wrapped = height(of: PrivacyRowFooter(text: long, accessibilityIdentifier: "long"))
        XCTAssertGreaterThan(wrapped, oneLine * 2, "a long footer was clipped instead of wrapping")
    }

    private var footerFont: Font {
        PrivacySettingsStyle.font(PrivacySettingsStyle.footerFace, PrivacySettingsStyle.footerSize)
    }

    private func height(of view: some View) -> CGFloat {
        NSHostingView(rootView: view.frame(width: Self.width)).fittingSize.height
    }
}
