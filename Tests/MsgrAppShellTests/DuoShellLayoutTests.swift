import AppKit
@testable import MsgrAppShell
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.11-IOS: the registered shell at the iPhone Duo's two window sizes, measured. Unfolded it is 669 x 951 pt
/// with a regular horizontal size class (the split layout); folded it is the 466 x 678 pt cover display, compact (the
/// tab bar). The shell decides only from `\.horizontalSizeClass`, so the host overrides that environment value, the
/// SwiftUI-level equivalent of a trait override, in an AppKit window: this target runs under macOS `swift test` only,
/// where there is no UIKit to host in. Every assertion reads a frame the shell's own `AdaptiveShellProbe` reported
/// after layout, never the presence of an element, and every wait is bounded on the probe's own report.
@MainActor
final class DuoShellLayoutTests: XCTestCase {
    private static let unfolded = CGSize(width: 669, height: 951)
    private static let folded = CGSize(width: 466, height: 678)
    private static let destinationRows = ["sidebar-chats", "sidebar-calls", "sidebar-stories", "sidebar-settings"]
    private static let allRows = destinationRows + ["sidebar-profile"]
    private static let accuracy: CGFloat = 0.5

    private var window: NSWindow?

    override func tearDown() async throws {
        DuoShellProbe.uninstall()
        window?.close()
        window = nil
    }

    // MARK: - AC1

    func testUnfoldedDuoShowsTheSplitLayoutWithinItsWidth() async throws {
        let probe = DuoShellProbe()
        let state = ShellState()
        window = hostRegular(state: state)
        await probe.wait(self, "the three columns laid out") { probe.hasRegularFrames(rows: Self.allRows) }

        XCTAssertEqual(probe.layouts.last?.layout, .regular)
        XCTAssertEqual(probe.layouts.last?.state, ObjectIdentifier(state))
        let sidebar = try XCTUnwrap(probe.sidebar)
        XCTAssertEqual(sidebar.width, MsgrMetric.sidebarWidth, accuracy: Self.accuracy)
        XCTAssertEqual(sidebar.width, 248, accuracy: Self.accuracy, "the sidebar is not 248 pt wide")
        try assertRowsListTheDestinations(probe)
        let columns = try [sidebar, XCTUnwrap(probe.frames[.contentColumn]), XCTUnwrap(probe.frames[.detailColumn])]
        try assertColumnsFit(columns, placeholder: XCTUnwrap(probe.frames[.detailPlaceholder]))
        try assertTargetsAreReachable(probe, sidebar: sidebar, content: columns[1])
        XCTAssertEqual(state.sidebarToggleLabel, "Hide sidebar")
    }

    // MARK: - AC2

    func testUnfoldedDuoHideSidebarCollapsesToTwoColumns() async throws {
        let probe = DuoShellProbe()
        let state = ShellState()
        let window = hostRegular(state: state)
        self.window = window
        await probe.wait(self, "the three columns laid out") { probe.hasRegularFrames(rows: Self.allRows) }
        let width = Self.unfolded.width
        let contentWidth = MsgrMetric.splitContentColumnWidth

        // Hide sidebar: a real click on the measured button. The settled frames are two columns from x = 0.
        try click(XCTUnwrap(probe.frames[.toggle]), in: window)
        await probe.wait(self, "the sidebar collapsed") {
            Self.near(probe.frames[.contentColumn]?.minX, 0) && Self.near(probe.frames[.detailColumn]?.maxX, width)
                && Self.near(probe.frames[.detailColumn]?.minX, contentWidth)
        }
        XCTAssertFalse(state.isSidebarVisible)
        XCTAssertEqual(state.sidebarToggleLabel, "Show sidebar")
        let content = try XCTUnwrap(probe.frames[.contentColumn])
        let detail = try XCTUnwrap(probe.frames[.detailColumn])
        XCTAssertEqual(content.width, contentWidth, accuracy: Self.accuracy)
        XCTAssertGreaterThan(detail.width, 0)
        XCTAssertEqual(content.maxX, detail.minX, accuracy: Self.accuracy)
        XCTAssertLessThanOrEqual(content.width + detail.width, width + Self.accuracy)

        // Show sidebar: the same button, re-measured where it now is. The three columns come back.
        probe.forgetSidebar()
        try click(XCTUnwrap(probe.frames[.toggle]), in: window)
        await probe.wait(self, "the sidebar came back") {
            Self.near(probe.sidebar?.minX, 0) && Self.near(probe.sidebar?.width, MsgrMetric.sidebarWidth)
                && Self.near(probe.frames[.contentColumn]?.minX, MsgrMetric.sidebarWidth)
                && Self.near(probe.frames[.detailColumn]?.maxX, width)
        }
        XCTAssertTrue(state.isSidebarVisible)
        XCTAssertEqual(state.sidebarToggleLabel, "Hide sidebar")
        let columns = try [
            XCTUnwrap(probe.sidebar), XCTUnwrap(probe.frames[.contentColumn]), XCTUnwrap(probe.frames[.detailColumn]),
        ]
        try assertColumnsFit(columns, placeholder: XCTUnwrap(probe.frames[.detailPlaceholder]))
    }

    // MARK: - AC3

    func testFoldedDuoShowsTheTabBar() async throws {
        let probe = DuoShellProbe()
        let state = ShellState()
        let destinations = ShellDestinations()
        let window = hostDuoShell(size: Self.folded, sizeClass: .compact, state: state, destinations: destinations)
        self.window = window
        await probe.wait(self, "the compact layout laid out") {
            probe.layouts.last?.layout == .compact && (probe.frames[.tabView]?.width ?? 0) > 0
        }

        XCTAssertEqual(probe.layouts.last?.state, ObjectIdentifier(state))
        XCTAssertFalse(probe.layouts.contains { $0.layout == .regular }, "the split layout was drawn folded")
        let tabView = try XCTUnwrap(probe.frames[.tabView])
        XCTAssertGreaterThan(tabView.height, 0)
        XCTAssertTrue(Self.contains(CGRect(origin: .zero, size: Self.folded), tabView), "\(tabView)")
        XCTAssertNil(probe.sidebar, "a sidebar laid out folded")
        XCTAssertTrue(probe.rows.isEmpty, "sidebar rows laid out folded")
        for element in [AdaptiveShellProbe.Element.contentColumn, .detailColumn, .detailPlaceholder, .toggle] {
            XCTAssertNil(probe.frames[element], "\(element) laid out folded")
        }
        XCTAssertEqual(destinations.visibleTabs, [.chats, .calls, .stories, .settings])
        XCTAssertEqual(try tabLabels(in: XCTUnwrap(window.contentView)), ["Chats", "Calls", "Stories", "Settings"])
    }

    // MARK: - Clauses

    /// The sidebar lists Chats, Calls, Stories and Settings top to bottom (and the profile row), and nothing else.
    private func assertRowsListTheDestinations(_ probe: DuoShellProbe) throws {
        let rows = try Self.destinationRows.map { try XCTUnwrap(probe.rows[$0], $0) }
        XCTAssertEqual(rows.map(\.minY), rows.map(\.minY).sorted(), "the rows are out of design order")
        XCTAssertEqual(Set(rows.map(\.minY)).count, 4, "two rows share a position")
        XCTAssertEqual(Set(probe.rows.keys), Set(Self.allRows), "a row other than the five the sidebar lists")
    }

    /// Every column fits inside the 669 pt window and the columns tile it: nothing negative, empty or past its edge.
    private func assertColumnsFit(_ columns: [CGRect], placeholder: CGRect) throws {
        let window = CGRect(origin: .zero, size: Self.unfolded)
        for (name, column) in zip(["sidebar", "content column", "detail column"], columns) {
            XCTAssertGreaterThan(column.width, 0, "\(name) has no width")
            XCTAssertGreaterThan(column.height, 0, "\(name) has no height")
            XCTAssertTrue(Self.contains(window, column), "\(name) \(column)")
        }
        XCTAssertEqual(columns[0].maxX, columns[1].minX, accuracy: Self.accuracy, "a gap or overlap after the sidebar")
        XCTAssertEqual(columns[1].maxX, columns[2].minX, accuracy: Self.accuracy, "a gap or overlap after the content")
        XCTAssertEqual(columns[2].maxX, Self.unfolded.width, accuracy: Self.accuracy)
        XCTAssertLessThanOrEqual(columns.map(\.width).reduce(0, +), Self.unfolded.width + Self.accuracy)
        XCTAssertTrue(Self.contains(columns[2], placeholder), "the placeholder \(placeholder) is clipped")
    }

    /// Every sidebar row and the Hide sidebar button: at least 44 pt, on screen, inside their own column.
    private func assertTargetsAreReachable(_ probe: DuoShellProbe, sidebar: CGRect, content: CGRect) throws {
        let window = CGRect(origin: .zero, size: Self.unfolded)
        for identifier in Self.allRows {
            let row = try XCTUnwrap(probe.rows[identifier], identifier)
            XCTAssertGreaterThanOrEqual(row.height, 44, "\(identifier) is under the 44 pt target")
            XCTAssertTrue(Self.contains(sidebar, row), "\(identifier) \(row) is outside the sidebar")
            XCTAssertTrue(Self.contains(window, row), "\(identifier) is off screen")
        }
        let toggle = try XCTUnwrap(probe.frames[.toggle])
        XCTAssertGreaterThanOrEqual(toggle.width, 44)
        XCTAssertGreaterThanOrEqual(toggle.height, 44)
        XCTAssertTrue(Self.contains(content, toggle), "the toggle \(toggle) is outside the content column")
        XCTAssertTrue(Self.contains(window, toggle), "the toggle is off screen")
    }

    // MARK: - Helpers

    private func hostRegular(state: ShellState) -> NSWindow {
        hostDuoShell(size: Self.unfolded, sizeClass: .regular, state: state, destinations: ShellDestinations())
    }

    private func click(_ frame: CGRect, in window: NSWindow) {
        clickDuoShell(CGPoint(x: frame.midX, y: frame.midY), in: window, height: Self.unfolded.height)
    }

    /// Whether `inner` lies inside `outer`, to the layout's half-point accuracy.
    private static func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.insetBy(dx: -accuracy, dy: -accuracy).contains(inner)
    }

    private static func near(_ value: CGFloat?, _ expected: CGFloat) -> Bool {
        guard let value else { return false }
        return abs(value - expected) <= accuracy
    }
}
