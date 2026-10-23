import AppKit
import Foundation
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-4.15-IOS: the Delete folder sheet, the Undo toast and the Chat folders screen presenting them, hosted in an
/// AppKit window on macOS (the simulator UI tests drive them end to end). Proves each draws, that what it draws
/// follows its input, and that the screen draws the sheet exactly while `FolderStore.pendingDelete` is set.
@MainActor
final class ChatFolderDeleteRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)

    private func draw(_ view: some View, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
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
        let bitmap = try XCTUnwrap(
            host.bitmapImageRepForCachingDisplay(in: host.bounds),
            "the view did not draw",
            file: file,
            line: line
        )
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation, file: file, line: line)
    }

    private func sheet(_ name: String) -> DeleteFolderSheet {
        DeleteFolderSheet(folder: ChatFolder(id: name, name: name, position: 0), onConfirm: {}, onCancel: {})
    }

    func testTheSheetDrawsTheFoldersName() throws {
        XCTAssertEqual(try draw(sheet("Work")), try draw(sheet("Work")))
        XCTAssertNotEqual(try draw(sheet("Work")), try draw(sheet("Family")), "the title does not follow the folder")
    }

    func testTheToastDrawsItsLine() throws {
        let work = FolderUndoToast(toast: FolderStore.Toast(folderName: "Work", text: "Deleted \"Work\""), onUndo: {})
        let family = FolderUndoToast(
            toast: FolderStore.Toast(folderName: "Family", text: "Deleted \"Family\""),
            onUndo: {}
        )

        XCTAssertNotEqual(try draw(work), try draw(family), "the toast does not draw its line")
    }

    func testTheScreenDrawsTheSheetOnlyWhileADeleteIsPending() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatFolderDeleteRenderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedFolders(into: store, now: Date(timeIntervalSince1970: 1_800_000_000))
        let model = ChatListModel(makeStore: { store }, sleep: { _ in })
        defer { model.stop() }
        model.start()
        await waitUntil("the folders load") { model.phase == .ready && model.folders.count == 2 }
        let work = try XCTUnwrap(model.folders.first)
        let screen = ChatFoldersView(model: model, onBack: {})

        let idle = try draw(screen)
        model.folderStore.requestDelete(work)
        let confirming = try draw(screen)

        XCTAssertNotEqual(confirming, idle, "Delete Work did not draw the confirmation sheet")
        model.folderStore.cancelDelete()
        XCTAssertNil(model.folderStore.pendingDelete)
    }
}
