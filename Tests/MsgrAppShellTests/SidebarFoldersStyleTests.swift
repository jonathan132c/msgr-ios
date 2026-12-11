@testable import MsgrAppShell
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.12-IOS: the sidebar's Folders section values (`SidebarStyle+Folders`) against design/msgr/iPadMain.dc.html:
/// the header's padding and face, the muted counts, the dashed New folder row, and the destination rows' geometry the
/// folder rows share — each through a MsgrDesign token.
final class SidebarFoldersStyleTests: XCTestCase {
    func testTheFoldersHeaderMatchesTheArtboard() {
        XCTAssertEqual(SidebarStyle.foldersTitle, "Folders")
        XCTAssertEqual(SidebarStyle.foldersHeaderPadding, EdgeInsets(top: 22, leading: 12, bottom: 8, trailing: 12))
        XCTAssertEqual(SidebarStyle.foldersHeaderInk, MsgrColor.muted)
    }

    func testFolderRowsShareTheDestinationRowsGeometryAndSelectedFill() {
        XCTAssertGreaterThanOrEqual(SidebarStyle.rowHeight, 44)
        XCTAssertEqual(SidebarStyle.rowHeight, 44)
        XCTAssertEqual(SidebarStyle.rowPadding, 12)
        XCTAssertEqual(SidebarStyle.rowSpacing, 12)
        XCTAssertEqual(SidebarStyle.rowIconSize, 20)
        XCTAssertEqual(SidebarStyle.selectedRowFill, MsgrColor.surface, "the selected folder is --surface")
        XCTAssertEqual(SidebarStyle.folderCountInk, MsgrColor.muted)
        XCTAssertEqual(SidebarStyle.folderSymbol, "folder")
    }

    func testTheNewFolderRowIsADashedMutedOutlineFourPointsBelowTheList() {
        XCTAssertEqual(SidebarStyle.newFolderTitle, "New folder")
        XCTAssertEqual(SidebarStyle.newFolderTop, 4)
        XCTAssertEqual(SidebarStyle.newFolderIconSize, 18)
        XCTAssertEqual(SidebarStyle.newFolderBorderWidth, 1)
        XCTAssertEqual(SidebarStyle.newFolderBorder, MsgrColor.border, "the artboard's dashed border is --line")
        XCTAssertEqual(SidebarStyle.newFolderInk, MsgrColor.muted)
        XCTAssertGreaterThan(SidebarStyle.newFolderDash, 0)
    }

    func testTheCountLabelIsSpokenAsChats() {
        XCTAssertEqual(SidebarStyle.folderCountLabel(0), "0 chats")
        XCTAssertEqual(SidebarStyle.folderCountLabel(1), "1 chat")
        XCTAssertEqual(SidebarStyle.folderCountLabel(7), "7 chats")
    }

    func testTheLinkedFooterRuleStaysAnIPadOnlyOne() {
        XCTAssertTrue(SidebarStyle.showsLinkedFooter(for: .pad))
        XCTAssertFalse(SidebarStyle.showsLinkedFooter(for: .phone))
    }
}
