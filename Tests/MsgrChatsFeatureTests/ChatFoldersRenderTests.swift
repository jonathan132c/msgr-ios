import AppKit
@testable import MsgrChatsFeature
import SwiftUI
import XCTest

/// MSGR-11.50-IOS: a folder row's text wraps at the accessibility text sizes instead of truncating to one line, and
/// keeps its one-line layout at the standard sizes. Measured: the hosted row's fitting height in an AppKit view on
/// macOS (the same harness as `ChatFolderDeleteRenderTests`), comparing a name that cannot fit one line with one that
/// can, at the same width and text size — so font scaling alone can never make it pass.
@MainActor
final class ChatFoldersRenderTests: XCTestCase {
    private static let width: CGFloat = 240
    private static let shortName = "Work"
    private static let longName = "Weekend climbing trips with the whole family and every friend from the old gym"

    private func height(name: String, size: DynamicTypeSize) -> CGFloat {
        let row = FolderRowText(name: name, detail: "6 chats", identifier: "row")
            .frame(width: Self.width)
            .environment(\.dynamicTypeSize, size)
        let host = NSHostingView(rootView: row)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    /// Red before the fix: `.lineLimit(1)` held the long name to one line, so both heights were equal.
    func testALongNameWrapsAtAnAccessibilitySize() {
        let short = height(name: Self.shortName, size: .accessibility3)
        let long = height(name: Self.longName, size: .accessibility3)

        XCTAssertGreaterThan(short, 0, "the row did not lay out")
        XCTAssertGreaterThan(
            long,
            short + 1,
            "the long name was truncated to one line at .accessibility3 (long \(long) pt, short \(short) pt)"
        )
    }

    func testTheStandardSizesKeepOneLine() {
        let short = height(name: Self.shortName, size: .large)
        let long = height(name: Self.longName, size: .large)

        XCTAssertGreaterThan(short, 0, "the row did not lay out")
        XCTAssertEqual(
            long,
            short,
            accuracy: 0.5,
            "the row's standard-size layout changed (long \(long) pt, short \(short) pt)"
        )
    }
}
