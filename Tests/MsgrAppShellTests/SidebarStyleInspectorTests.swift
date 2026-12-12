@testable import MsgrAppShell
import XCTest

/// MSGR-32.5-IOS: the layout rule for the info inspector, from the width alone (never the device or the orientation).
/// With Chat info open and room for it, the sidebar gives way, the chat list narrows to 320 pt and the detail column
/// holds the conversation beside the 360 pt inspector; anywhere else the MSGR-32.11-IOS result is unchanged.
final class SidebarStyleInspectorTests: XCTestCase {
    func testTheInspectorFitsFromNineHundredFourPoints() {
        // 320 + 360 + the 224 pt detail minimum.
        XCTAssertTrue(SidebarStyle.inspectorFits(width: 904))
        XCTAssertFalse(SidebarStyle.inspectorFits(width: 903))
        XCTAssertTrue(SidebarStyle.inspectorFits(width: 1180))
        XCTAssertTrue(SidebarStyle.inspectorFits(width: 1210))
        XCTAssertFalse(SidebarStyle.inspectorFits(width: 834), "the iPad Pro 11-inch in portrait")
        XCTAssertFalse(SidebarStyle.inspectorFits(width: 669), "the unfolded iPhone Duo")
    }

    func testOpenAtTheArtboardWidthTheSidebarGivesWayAndTheListNarrowsTo320() {
        for width in [CGFloat(1180), 1210, 904] {
            let layout = SidebarStyle.columns(width: width, sidebarVisible: true, chatInfoOpen: true)
            XCTAssertTrue(layout.showsInspector, "\(width) pt")
            XCTAssertTrue(layout.showsDetail, "\(width) pt")
            XCTAssertEqual(layout.contentWidth, 320, "\(width) pt")
            XCTAssertFalse(layout.showsSidebar(requested: true), "\(width) pt: the sidebar stayed beside the inspector")
        }
    }

    func testClosingTheInfoRestoresTheSidebarTheUserHadAndTheThreeFortyPointList() {
        // The state is never touched: closing the info restores whatever the user had.
        let shown = SidebarStyle.columns(width: 1180, sidebarVisible: true, chatInfoOpen: false)
        XCTAssertEqual(shown, SidebarStyle.Columns(showsDetail: true, contentWidth: 340))
        XCTAssertTrue(shown.showsSidebar(requested: true))
        let hidden = SidebarStyle.columns(width: 1180, sidebarVisible: false, chatInfoOpen: false)
        XCTAssertFalse(hidden.showsSidebar(requested: false))
        XCTAssertEqual(hidden.contentWidth, 340)
    }

    func testWithoutRoomTheResultIsTheMsgr3211OneAndNothingIsAnInspector() {
        for width in [CGFloat(903), 834, 669] {
            for visible in [true, false] {
                let open = SidebarStyle.columns(width: width, sidebarVisible: visible, chatInfoOpen: true)
                let closed = SidebarStyle.columns(width: width, sidebarVisible: visible, chatInfoOpen: false)
                XCTAssertEqual(open, closed, "\(width) pt, sidebar \(visible): chat info changed the layout")
                XCTAssertFalse(open.showsInspector)
            }
        }
        let portrait = SidebarStyle.columns(width: 834, sidebarVisible: true, chatInfoOpen: true)
        XCTAssertEqual(portrait, SidebarStyle.Columns(showsDetail: true, contentWidth: 340))
        XCTAssertTrue(portrait.showsSidebar(requested: true))
    }

    func testWithTheInfoClosedNothingChangesAtAnyWidth() {
        for width in stride(from: CGFloat(400), through: 1400, by: 1) {
            for visible in [true, false] {
                XCTAssertEqual(
                    SidebarStyle.columns(width: width, sidebarVisible: visible),
                    SidebarStyle.columns(width: width, sidebarVisible: visible, chatInfoOpen: false)
                )
                XCTAssertFalse(SidebarStyle.columns(width: width, sidebarVisible: visible).showsInspector)
            }
        }
    }
}
