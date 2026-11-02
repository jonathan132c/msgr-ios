import AppKit
import Foundation
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-4.16-IOS: the folder chip's options menu and the chat list's delete surfaces, hosted in an AppKit window on
/// macOS (ChatFolderChipMenuUITests drives the gesture, the menu, the sheet and Undo end to end on the simulator).
/// Proves
/// the menu draws its folder, that the card is kept on screen, and that the chat list draws the Undo toast only for
/// a deletion the chip menu made (its own copy) and never another screen's confirmation sheet.
@MainActor
final class FolderChipMenuRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)

    private var directory: URL?

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
    }

    // MARK: - The menu's own drawing and placement

    func testTheMenuDrawsItsFoldersNameAndCount() throws {
        let work = ChatFolder(id: "w", name: "Work", position: 0, chatCount: 6)
        let family = ChatFolder(id: "f", name: "Family", position: 1, chatCount: 3)
        let workAgain = try draw(menu(work))

        XCTAssertEqual(try draw(menu(work)), workAgain)
        XCTAssertNotEqual(try draw(menu(family)), workAgain, "the menu does not draw its folder")
        XCTAssertNotEqual(
            try draw(menu(ChatFolder(id: "w", name: "Work", position: 0, chatCount: 2))),
            workAgain,
            "the menu does not draw the folder's count"
        )
    }

    func testTheMenuFollowsItsChip() throws {
        let work = ChatFolder(id: "w", name: "Work", position: 0, chatCount: 6)

        XCTAssertNotEqual(
            try draw(menu(work, chipX: 80)),
            try draw(menu(work, chipX: 160)),
            "the menu is not anchored to its chip"
        )
    }

    func testTheCardStartsUnderTheChipAndStaysInsideTheScreen() {
        let width = Self.screen.width
        XCTAssertEqual(FolderChipMenu.cardMinX(chipMinX: 80, containerWidth: width), 80, "Work's menu moved")
        XCTAssertEqual(FolderChipMenu.cardMinX(chipMinX: 138, containerWidth: width), 138)
        XCTAssertEqual(
            FolderChipMenu.cardMinX(chipMinX: 300, containerWidth: width),
            width - ChatListStyle.folderMenuWidth - ChatListStyle.folderMenuEdgeInset,
            "a chip near the trailing edge pushed the card off screen"
        )
        XCTAssertEqual(FolderChipMenu.cardMinX(chipMinX: -40, containerWidth: width), ChatListStyle.folderMenuEdgeInset)
    }

    func testTheMenuLabelsWrapAtAccessibilityTextSizes() {
        XCTAssertEqual(FolderChipMenu.labelLineLimit(for: .large), 1)
        XCTAssertEqual(FolderChipMenu.labelLineLimit(for: .xxxLarge), 1)
        XCTAssertNil(
            FolderChipMenu.labelLineLimit(for: .accessibility1),
            "the fixed-width card truncates its labels at accessibility sizes"
        )
        XCTAssertNil(FolderChipMenu.labelLineLimit(for: .accessibility5))
    }

    // MARK: - The chat list's delete surfaces (AC5)

    func testTheChatListDrawsTheToastOnlyForAChipMenuDeletion() async throws {
        let menuDeletion = try await chatListAfterDeletingWork(
            toastText: ChatFoldersPresenter.deletedToastKeptInAll("Work")
        )
        let screenDeletion = try await chatListAfterDeletingWork(toastText: nil)

        XCTAssertEqual(menuDeletion.toast, "Deleted \"Work\". Chats kept in All.")
        XCTAssertEqual(screenDeletion.toast, "Deleted \"Work\"")
        XCTAssertNotEqual(
            menuDeletion.bitmap,
            screenDeletion.bitmap,
            "the chat list draws no toast after a chip-menu deletion, or draws the Chat folders screen's"
        )
    }

    func testTheChatListNeverDrawsAnotherScreensConfirmationSheet() async throws {
        let (model, chatList) = try await hostChatList()
        let idle = try draw(chatList)

        try model.folderStore.requestDelete(XCTUnwrap(model.folders.first))

        XCTAssertNotNil(model.folderStore.pendingDelete)
        XCTAssertEqual(try draw(chatList), idle, "the chat list drew the Chat folders screen's sheet")
        model.folderStore.cancelDelete()
    }

    // MARK: - Hosting

    private func menu(_ folder: ChatFolder, chipX: CGFloat = 80) -> FolderChipMenu {
        FolderChipMenu(
            folder: folder,
            chipFrame: CGRect(x: chipX, y: 176, width: 72, height: 36),
            containerSize: Self.screen,
            isSelected: false,
            onEdit: {},
            onReorder: {},
            onDelete: {},
            onClose: {}
        )
    }

    private func draw(_ view: some View) throws -> Data {
        let host = NSHostingView(rootView: view.environment(\.msgrBlockScreenshots, false))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.screen),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the view did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }

    /// The production chat list over a seeded throwaway store (Work 6 chats, Family 3), loaded.
    private func hostChatList() async throws -> (ChatListModel, ChatListView) {
        let directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderChipMenuRenderTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let storeDirectory = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: storeDirectory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedFolders(into: store, now: Date(timeIntervalSince1970: 1_800_000_000))
        // A 600 s undo window on the real sleeper, so the toast cannot expire under the test (the production 5 s window
        // and its expiry stay pinned by FolderStoreTests).
        let model = ChatListModel(makeStore: { store }, folderUndoWindow: .seconds(600))
        addTeardownBlock { @MainActor in model.stop() }
        model.start()
        await waitUntil("the folders load", timeout: 3) { model.phase == .ready && model.folders.count == 2 }
        return (model, ChatListView(model: model))
    }

    /// Deletes Work through `FolderStore` with `toastText` and draws the chat list once the deletion has landed.
    private func chatListAfterDeletingWork(toastText: String?) async throws -> (toast: String?, bitmap: Data) {
        let (model, chatList) = try await hostChatList()
        try model.folderStore.requestDelete(XCTUnwrap(model.folders.first))

        try model.folderStore.confirmDelete(toastText: toastText)

        await waitUntil("Work is deleted", timeout: 3) { model.folders.map(\.name) == ["Family"] }
        return try (model.folderStore.toast?.text, draw(chatList))
    }
}
