import AppKit
import Foundation
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-4.16-IOS AC6: a user folder chip exposes the "Folder options" accessibility action, and performing it opens
/// the same folder menu the long press opens. XCUITest has no public API to invoke a SwiftUI custom accessibility
/// action (ChatFolderChipMenuUITests audits the menu once a press has opened it), so this drives the action on macOS
/// through the production chat list hosted in an AppKit window: the chip is found in the hosted view's accessibility
/// tree by its identifier, its custom action is performed as an assistive technology performs it, and the menu is
/// then found in the same tree (`folder-menu`). The built-in All and Unread chips must carry no such action.
@MainActor
final class FolderChipActionTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)

    private var directory: URL?
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
    }

    func testTheFolderOptionsActionOpensTheMenuWithoutSelecting() async throws {
        let (model, host) = try await hostChatList()
        let work = try XCTUnwrap(element("chip-folder-Work", in: host), "no Work chip in the accessibility tree")
        let action = try XCTUnwrap(
            folderOptions(of: work),
            "the Work chip exposes no \"\(ChatFoldersPresenter.folderOptionsAction)\" action"
        )
        XCTAssertNil(element("folder-menu", in: host), "the menu was open before the action")

        XCTAssertTrue(perform(action), "the Folder options action reported that it did nothing")

        let opened = await waitForElement("folder-menu", in: host)
        XCTAssertTrue(opened, "the Folder options action opened no menu")
        for identifier in ["folder-menu-title", "folder-menu-edit", "folder-menu-reorder", "folder-menu-delete"] {
            XCTAssertNotNil(element(identifier, in: host), "the action's menu has no \(identifier)")
        }
        XCTAssertEqual(model.filter, .all, "the Folder options action also selected Work")
    }

    func testOnlyUserFolderChipsHaveTheFolderOptionsAction() async throws {
        let (_, host) = try await hostChatList()

        for identifier in ["chip-all", "chip-unread"] {
            let chip = try XCTUnwrap(element(identifier, in: host), "no \(identifier) in the accessibility tree")
            XCTAssertNil(folderOptions(of: chip), "\(identifier) exposes a Folder options action")
        }
        let family = try XCTUnwrap(element("chip-folder-Family", in: host), "no Family chip in the accessibility tree")
        XCTAssertNotNil(folderOptions(of: family), "the Family chip exposes no Folder options action")
    }

    // MARK: - Accessibility tree

    /// SwiftUI's own tree nodes answer the NSAccessibility methods without declaring the Swift protocol, so the tree
    /// is read through Objective-C dynamic dispatch.
    private func identifier(of node: AnyObject) -> String? {
        node.accessibilityIdentifier?()
    }

    private func children(of node: AnyObject) -> [AnyObject] {
        (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
    }

    private func folderOptions(of node: AnyObject) -> NSAccessibilityCustomAction? {
        node.accessibilityCustomActions?()?.first { $0.name == ChatFoldersPresenter.folderOptionsAction }
    }

    /// Performs `action` as an assistive technology does: its handler, else its target-selector pair.
    private func perform(_ action: NSAccessibilityCustomAction) -> Bool {
        if let handler = action.handler {
            return handler()
        }
        guard let target = action.target as? NSObject, let selector = action.selector else { return false }
        _ = target.perform(selector, with: action)
        return true
    }

    /// The first element under `host` whose accessibility identifier is `identifier`, breadth first.
    private func element(_ identifier: String, in host: NSView) -> AnyObject? {
        var queue: [AnyObject] = [host]
        var seen = Set<ObjectIdentifier>()
        while !queue.isEmpty {
            let node = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            if self.identifier(of: node) == identifier {
                return node
            }
            queue += children(of: node)
        }
        return nil
    }

    /// Waits (at most 3 s) for `identifier` to appear in `host`'s accessibility tree, re-laying the host out and
    /// re-reading the tree each time the main run loop has turned. The tree publishes no change signal of its own,
    /// so the condition itself is the signal: returns as soon as it holds, `false` at the deadline.
    private func waitForElement(_ identifier: String, in host: NSView) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if element(identifier, in: host) != nil {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: - Hosting

    /// The production chat list over a seeded throwaway store (Work 6 chats, Family 3), loaded and on screen.
    private func hostChatList() async throws -> (ChatListModel, NSView) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderChipActionTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedFolders(into: store, now: Date(timeIntervalSince1970: 1_800_000_000))
        let model = ChatListModel(makeStore: { store })
        addTeardownBlock { @MainActor in model.stop() }
        model.start()
        await waitUntil("the folders load", timeout: 3) { model.phase == .ready && model.folders.count == 2 }

        // SwiftUI builds its accessibility tree only once an assistive client has asked for it; this is the request
        // such a client makes (AXEnhancedUserInterface through the informal setter, sent dynamically because its
        // typed form is deprecated). Without it the hosting view reports no children at all.
        // This host setup and waitForElement(_:in:) are repeated in AddMembersRenderInspector.swift
        // (MsgrConversationFeatureTests; no shared test-support target): change both together.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: true as NSNumber,
            with: "AXEnhancedUserInterface"
        )
        let host = NSHostingView(rootView: ChatListView(model: model).environment(\.msgrBlockScreenshots, false))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.screen),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        host.display()
        let loaded = await waitForElement("chip-folder-Work", in: host)
        XCTAssertTrue(loaded, "the folder chips never reached the accessibility tree")
        return (model, host)
    }
}
