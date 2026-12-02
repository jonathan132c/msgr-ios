@testable import MsgrChatsFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-4.18-IOS: the Chat folders screen's exact copy (design/msgr/Folders.dc.html), the name sheet's two modes, and
/// the style roles the screen draws with. The typography clause (the title in `MsgrFont.display`) is pinned here
/// because a UI test cannot read a font family.
@MainActor
final class ChatFoldersPresenterTests: XCTestCase {
    func testTheCopyIsTheArtboards() {
        XCTAssertEqual(ChatFoldersPresenter.title, "Chat folders")
        XCTAssertEqual(ChatFoldersPresenter.backLabel, "Back to chats")
        XCTAssertEqual(
            ChatFoldersPresenter.intro,
            "Drag to reorder. Deleting a folder never deletes the chats in it."
        )
        XCTAssertEqual(ChatFoldersPresenter.allChatsName, "All chats")
        XCTAssertEqual(ChatFoldersPresenter.allChatsDetail, "Always first, can't be removed")
        XCTAssertEqual(ChatFoldersPresenter.unreadName, "Unread")
        XCTAssertEqual(ChatFoldersPresenter.unreadDetail, "Built-in filter, can't be removed")
        XCTAssertEqual(ChatFoldersPresenter.createTitle, "Create folder")
    }

    func testCountsReadAsTheArtboardsRule() {
        XCTAssertEqual(ChatFoldersPresenter.countText(6), "6 chats")
        XCTAssertEqual(ChatFoldersPresenter.countText(3), "3 chats")
        XCTAssertEqual(ChatFoldersPresenter.countText(1), "1 chat")
        XCTAssertEqual(ChatFoldersPresenter.countText(0), "0 chats")
        XCTAssertEqual(ChatFoldersPresenter.rowLabel(name: "Work", detail: "6 chats"), "Work, 6 chats")
    }

    func testEachUserFolderNamesItsActions() {
        let work = ChatFolder(id: "w", name: "Work", position: 0, chatCount: 6)

        XCTAssertEqual(ChatFoldersPresenter.reorderLabel(work), "Reorder Work")
        XCTAssertEqual(ChatFoldersPresenter.editLabel(work), "Edit Work")
    }

    // MARK: - Delete and Undo (MSGR-4.15-IOS)

    func testTheDeleteCopyIsTheArtboards() {
        let work = ChatFolder(id: "w", name: "Work", position: 0, chatCount: 6)

        XCTAssertEqual(ChatFoldersPresenter.deleteLabel(work), "Delete Work")
        XCTAssertEqual(ChatFoldersPresenter.confirmTitle("Work"), "Delete \"Work\"?")
        XCTAssertEqual(ChatFoldersPresenter.confirmBody, "The folder is removed. Its chats stay in All chats.")
        XCTAssertEqual(ChatFoldersPresenter.confirmAction, "Delete folder")
        XCTAssertEqual(ChatFoldersPresenter.cancel, "Cancel")
        XCTAssertEqual(ChatFoldersPresenter.deletedToast("Work"), "Deleted \"Work\"")
        XCTAssertEqual(ChatFoldersPresenter.undo, "Undo")
        XCTAssertEqual(FolderStore.undoWindow, .seconds(5))
    }

    func testDeleteIsStyledWarnAndTheSheetAndToastAreTheArtboards() {
        assertColor(ChatListStyle.foldersDelete, 0xFF6B6B, "Delete <name>")
        assertColor(MsgrColor.warn, 0xFF6B6B, "MsgrColor.warn")
        assertColor(ChatListStyle.foldersSheetBackground, 0x171C1F, "sheet")
        assertColor(ChatListStyle.foldersSheetBody, 0x9BA7A6, "sheet body")
        // MSGR-27.8-IOS: the Delete folder confirmation is filled with the shared warn fade under white text.
        XCTAssertEqual(ChatListStyle.foldersConfirmFill, MsgrColor.warnFade)
        assertColor(ChatListStyle.foldersConfirmText, 0xFFFFFF, "Delete folder text")
        // MSGR-27.12-IOS: Cancel is a secondary button on the neutral fade (DesignSystem.dc.html's Cancel), flat
        // `surface2` (#1F262A) only while disabled.
        XCTAssertEqual(ChatListStyle.foldersCancelFill.fill(isEnabled: true), .fade(MsgrColor.neutralFade))
        XCTAssertEqual(ChatListStyle.foldersCancelFill.fill(isEnabled: false), .flat(MsgrColor.surface2))
        assertColor(MsgrColor.neutralFade.start, 0x283036, "Cancel fill start")
        assertColor(MsgrColor.neutralFade.end, 0x191F22, "Cancel fill end")
        assertColor(ChatListStyle.foldersCancelText, 0xEEF1EC, "Cancel text")
        assertColor(ChatListStyle.foldersToastFill, 0x1F262A, "toast")
        assertColor(ChatListStyle.foldersToastText, 0xEEF1EC, "toast text")
        assertColor(ChatListStyle.foldersUndo, 0x7DBDF8, "Undo")
        assertColor(ChatListStyle.foldersSheetScrim, 0x050708, "scrim")
        XCTAssertEqual(
            ChatListStyle.foldersSheetScrim.resolve(in: MsgrAppearance.environment(.dark)).opacity,
            0.7,
            accuracy: 0.01,
            "scrim opacity"
        )
    }

    func testTheSheetAndToastSizesAreTheArtboardsAndClear44Points() {
        XCTAssertEqual(ChatListStyle.foldersSheetCornerRadius, 28)
        XCTAssertEqual(ChatListStyle.foldersSheetTopPadding, 24)
        XCTAssertEqual(ChatListStyle.foldersSheetBottomPadding, 32)
        XCTAssertEqual(ChatListStyle.foldersSheetGap, 14)
        XCTAssertEqual(ChatListStyle.foldersSheetTitleSize, 22)
        XCTAssertEqual(ChatListStyle.foldersSheetTitleFace, MsgrFont.displayBold)
        XCTAssertEqual(ChatListStyle.foldersSheetButtonHeight, 52)
        XCTAssertEqual(ChatListStyle.foldersSheetButtonCornerRadius, 18)
        XCTAssertEqual(ChatListStyle.foldersToastHeight, 52)
        XCTAssertEqual(ChatListStyle.foldersToastCornerRadius, 16)
        XCTAssertGreaterThanOrEqual(ChatListStyle.foldersSheetButtonHeight, 44)
        XCTAssertGreaterThanOrEqual(ChatListStyle.foldersToastHeight, 44)
    }

    // MARK: - The folder chip's options menu (MSGR-4.16-IOS)

    func testTheChipMenuCopyIsTheArtboards() {
        XCTAssertEqual(ChatFoldersPresenter.folderOptionsAction, "Folder options")
        XCTAssertEqual(ChatFoldersPresenter.menuEdit, "Edit folder")
        XCTAssertEqual(ChatFoldersPresenter.menuReorder, "Reorder folders")
        XCTAssertEqual(ChatFoldersPresenter.menuDelete, "Delete folder")
        XCTAssertEqual(ChatFoldersPresenter.menuClose, "Close folder options")
        XCTAssertEqual(ChatFoldersPresenter.menuLabel("Work"), "Work folder options")
        XCTAssertEqual(ChatFoldersPresenter.deletedToastKeptInAll("Work"), "Deleted \"Work\". Chats kept in All.")
        XCTAssertNotEqual(
            ChatFoldersPresenter.deletedToastKeptInAll("Work"),
            ChatFoldersPresenter.deletedToast("Work"),
            "the chip menu's toast must read differently from the Chat folders screen's"
        )
    }

    // MARK: - MSGR-11.50-IOS

    func testAFailedReorderHasItsOwnLine() {
        XCTAssertEqual(ChatFoldersPresenter.reorderFailedText, "Couldn't move the folder. Try again.")
    }

    func testFolderRowsWrapOnlyAtTheAccessibilitySizes() {
        XCTAssertEqual(FolderRowText.lineLimit(for: .large), 1)
        XCTAssertEqual(FolderRowText.lineLimit(for: .xxxLarge), 1)
        XCTAssertNil(FolderRowText.lineLimit(for: .accessibility1))
        XCTAssertNil(FolderRowText.lineLimit(for: .accessibility5))
    }

    // MARK: - The name sheet

    func testTheSheetCreatesOrRenamesWithTheSameFields() {
        let work = ChatFolder(id: "w", name: "Work", position: 0, chatCount: 6)

        XCTAssertEqual(NewFolderSheet.Mode.create.title, "New folder")
        XCTAssertEqual(NewFolderSheet.Mode.create.confirmTitle, "Create")
        XCTAssertEqual(NewFolderSheet.Mode.create.initialName, "")
        XCTAssertEqual(NewFolderSheet.Mode.rename(work).title, "Edit Work")
        XCTAssertEqual(NewFolderSheet.Mode.rename(work).confirmTitle, "Save")
        XCTAssertEqual(NewFolderSheet.Mode.rename(work).initialName, "Work", "the rename sheet is not prefilled")
        XCTAssertNotEqual(NewFolderSheet.Mode.create.id, NewFolderSheet.Mode.rename(work).id)
    }

    func testTheSheetExplainsEachRefusal() {
        XCTAssertEqual(NewFolderSheet.message(for: .invalidFolderName), "Enter a folder name.")
        XCTAssertEqual(NewFolderSheet.message(for: .folderNameTaken), "A folder with that name already exists.")
        XCTAssertEqual(NewFolderSheet.message(for: .writeFailed), "The folder could not be created.")
        let work = ChatFolder(id: "w", name: "Work", position: 0)
        XCTAssertEqual(
            NewFolderSheet.message(for: .writeFailed, mode: .rename(work)),
            "The folder could not be renamed."
        )
    }

    // MARK: - Style

    func testTheTitleIsTheDisplayFamilyAt26Points() {
        XCTAssertEqual(ChatListStyle.titleFamily, MsgrFont.display)
        XCTAssertEqual(ChatListStyle.foldersTitleFace, MsgrFont.displayBold)
        XCTAssertTrue(
            ChatListStyle.foldersTitleFace.hasPrefix(MsgrFont.display.replacingOccurrences(of: " ", with: "")),
            "the folders title is not a face of the display family"
        )
        XCTAssertEqual(ChatListStyle.foldersTitleSize, 26)
        XCTAssertEqual(ChatListStyle.foldersTitleTracking, -0.3)
        XCTAssertEqual(ChatListStyle.foldersHeaderHeight, 52)
    }

    func testRowsAndActionsMatchTheArtboardAndClear44Points() {
        XCTAssertEqual(ChatListStyle.foldersRowHeight, 56)
        XCTAssertEqual(ChatListStyle.foldersCardCornerRadius, 20)
        XCTAssertEqual(ChatListStyle.foldersCreateHeight, 52)
        XCTAssertEqual(ChatListStyle.foldersCreateCornerRadius, 18)
        XCTAssertGreaterThanOrEqual(ChatListStyle.foldersRowHeight, 44)
        XCTAssertGreaterThanOrEqual(ChatListStyle.foldersCreateHeight, 44)
        XCTAssertGreaterThanOrEqual(ChatListStyle.minHitTarget, 44, "the handle, Edit and Back squares")
    }

    func testTheScreensColorsAreTheArtboards() {
        assertColor(ChatListStyle.foldersCard, 0x171C1F, "card")
        assertColor(ChatListStyle.foldersIntro, 0x9BA7A6, "intro")
        assertColor(ChatListStyle.foldersRowDetail, 0x9BA7A6, "row detail")
        assertColor(ChatListStyle.foldersHandle, 0x4A565B, "reorder handle")
        assertColor(ChatListStyle.foldersEdit, 0xEEF1EC, "edit pencil")
        assertColor(ChatListStyle.foldersCreateText, 0x7DBDF8, "Create folder")
        assertColor(ChatListStyle.foldersCreateBorder, 0x2A3338, "Create folder border")
        assertColor(ChatListStyle.foldersRowSeparator, 0x0F1315, "row border")
    }

    private func assertColor(
        _ color: Color,
        _ hex: UInt32,
        _ role: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let resolved = color.resolve(in: MsgrAppearance.environment(.dark))
        let expected = [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF].map { Float($0) / 255 }
        let actual = [resolved.red, resolved.green, resolved.blue]
        for (channel, (want, got)) in zip(["red", "green", "blue"], zip(expected, actual)) {
            XCTAssertEqual(got, want, accuracy: 0.5 / 255, "\(role) \(channel)", file: file, line: line)
        }
    }
}
