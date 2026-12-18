import AppKit
import Foundation
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-11.277-IOS: the chat row's screenshot warning dot is not a VoiceOver stop of its own. The row's one label
/// names the flag ("..., Allows screenshots") and the tile's dot element is hidden with the tile, while the dot is
/// still DRAWN at the tile's top-left corner (the measured frame is unchanged).
@MainActor
final class ChatRowScreenshotDotAccessibilityTests: XCTestCase {
    private static let phrase = ", \(MsgrScreenshotWarningDot.label)"
    private static let peerAci = "8b0f5a7e-3c2d-4e61-9f8a-1d2c3b4a5e6f"
    private static let key = Data(repeating: 0x5D, count: PeerProfileStore.keyLength)
    private static let rowID = "mara-okafor"
    private static let dotID = "chat-row-mara-okafor-screenshot-dot"

    private var directory: URL?
    private var window: NSWindow?

    override func setUp() async throws {
        MsgrTestProbe.isRecording = true
        MsgrTestProbe.reset()
    }

    override func tearDown() async throws {
        window?.close()
        window = nil
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
    }

    // MARK: Presenter

    private func presenter() -> ChatRowPresenter {
        ChatRowPresenter(
            now: Date(timeIntervalSince1970: 1_800_000_000),
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    private func entry(kind: ConversationKind, flagged: Bool) -> ChatListEntry {
        ChatListEntry(
            id: "c", kind: kind, title: "Mara Okafor", unreadCount: 0, pinned: false, folderID: nil,
            lastMessageAt: nil, latestBody: nil, draft: nil, peerScreenshotsAllowed: flagged
        )
    }

    func testAFlaggedDirectRowsLabelNamesTheFlagBeforeTheTypingPhrase() {
        var row = presenter().row(for: entry(kind: .direct, flagged: true))
        XCTAssertTrue(row.peerScreenshotsAllowed)
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .initials), "Mara Okafor, Allows screenshots"
        )
        row.typingText = "typing"
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .initials),
            "Mara Okafor, Allows screenshots, typing"
        )
    }

    func testUnflaggedAndGroupRowLabelsDoNotMentionTheFlag() {
        let unflagged = presenter().row(for: entry(kind: .direct, flagged: false))
        XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: unflagged, avatar: .initials), "Mara Okafor")
        // A group never carries the flag, even when its storage row claims it.
        let group = presenter().row(for: entry(kind: .group, flagged: true))
        XCTAssertFalse(group.peerScreenshotsAllowed)
        XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: group, avatar: .initials), "Mara Okafor")
    }

    // MARK: Hosted accessibility tree

    func testTheHostedRowNamesTheFlagAndExposesNoSeparateDotElement() async throws {
        let host = try await hostChatList(flagged: true)
        await waitUntilFrame(Self.dotID)
        let rowFound = await waitForElement("chat-row-\(Self.rowID)", in: host) {
            Self.label(of: $0).contains(Self.phrase)
        }
        XCTAssertTrue(rowFound, "the row's one label never named the flag: \(dump(host))")

        let separate = nodes(in: host).filter { Self.label(of: $0) == MsgrScreenshotWarningDot.label }
        XCTAssertTrue(separate.isEmpty, "the dot is a separate accessibility element: \(dump(host))")
        XCTAssertNil(element("chat-row-mara-okafor-screenshot-dot", in: host), "the dot's identifier is exposed")
    }

    func testTheDotIsStillDrawnAtTheTilesTopLeft() async throws {
        _ = try await hostChatList(flagged: true)
        await waitUntilFrame(Self.dotID)
        let dot = try XCTUnwrap(MsgrTestProbe.frames[Self.dotID], "the dot was not drawn")
        XCTAssertEqual(dot.width, 12, accuracy: 0.5, "25 % of the 48 pt tile")
        // The tile sits `screenPadding` in from the row's (window's) leading edge; the dot is at the tile's corner.
        XCTAssertEqual(dot.minX, ChatListStyle.screenPadding, accuracy: 0.5, "not at the tile's left edge")
    }

    func testAnUnflaggedPeerHasNoPhraseAndNoDot() async throws {
        let host = try await hostChatList(flagged: false)
        let rowFound = await waitForElement("chat-row-\(Self.rowID)", in: host) { !Self.label(of: $0).isEmpty }
        XCTAssertTrue(rowFound, "the row never reached the accessibility tree")
        XCTAssertFalse(nodes(in: host).contains { Self.label(of: $0).contains(MsgrScreenshotWarningDot.label) })
        XCTAssertNil(MsgrTestProbe.frames[Self.dotID], "an unflagged peer drew the dot")
    }

    // MARK: Hosting

    private func hostChatList(flagged: Bool) async throws -> NSView {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatRowScreenshotDotAccessibilityTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try store.insertConversation(
            NewConversation(
                id: Self.rowID, kind: .direct, title: "Mara Okafor", recipientAci: Self.peerAci, unreadCount: 0
            )
        )
        try store.insertMessage(
            NewMessage(id: "mara-1", conversationID: Self.rowID, timestamp: 1_800_000_000_000, body: "Hello")
        )
        if flagged {
            let peers = PeerProfileStore(database: database)
            try peers.learnProfileKey(aci: Self.peerAci, key: Self.key)
            let profile = FetchedProfile(name: nil, about: nil, avatar: nil, screenshotsAllowed: true)
            try peers.recordFetch(aci: Self.peerAci, key: Self.key, profile: profile, now: 1)
        }
        let model = ChatListModel(makeStore: { store })
        addTeardownBlock { @MainActor in model.stop() }
        model.start()
        await waitUntil("the row loads", timeout: 5) { model.phase == .ready && !model.rows.isEmpty }

        // SwiftUI builds its accessibility tree only once an assistive client has asked for it (FolderChipActionTests).
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: true as NSNumber,
            with: "AXEnhancedUserInterface"
        )
        let host = NSHostingView(rootView: ChatListView(model: model).environment(\.msgrBlockScreenshots, false))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: CGSize(width: 390, height: 844)),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        host.display()
        return host
    }

    /// Waits, bounded, for a probe frame: its own signal (`MsgrTestProbe.onChange`), never a fixed sleep.
    private func waitUntilFrame(_ id: String) async {
        let arrived = expectation(description: "the \(id) frame is recorded")
        arrived.assertForOverFulfill = false
        if MsgrTestProbe.frames[id] != nil {
            arrived.fulfill()
        }
        MsgrTestProbe.onChange = {
            if MsgrTestProbe.frames[id] != nil {
                arrived.fulfill()
            }
        }
        await fulfillment(of: [arrived], timeout: 5)
        MsgrTestProbe.onChange = nil
    }

    // MARK: Accessibility tree

    private static func identifier(of node: AnyObject) -> String? {
        node.accessibilityIdentifier?()
    }

    private static func label(of node: AnyObject) -> String {
        node.accessibilityLabel?() ?? ""
    }

    private func children(of node: AnyObject) -> [AnyObject] {
        (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
    }

    /// Every node under `host`, breadth first.
    private func nodes(in host: NSView) -> [AnyObject] {
        var queue: [AnyObject] = [host]
        var seen = Set<ObjectIdentifier>()
        var all: [AnyObject] = []
        while !queue.isEmpty {
            let node = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            all.append(node)
            queue += children(of: node)
        }
        return all
    }

    private func element(_ identifier: String, in host: NSView) -> AnyObject? {
        nodes(in: host).first { Self.identifier(of: $0) == identifier }
    }

    /// The tree as `identifier: label` lines, for a failure message.
    private func dump(_ host: NSView) -> String {
        nodes(in: host).map { "\(Self.identifier(of: $0) ?? "-"): \(Self.label(of: $0))" }.joined(separator: " | ")
    }

    /// Waits (at most 3 s) for the `identifier` element to satisfy `condition`, re-laying the host out and re-reading
    /// the tree each time the main run loop has turned. The tree publishes no change signal of its own, so the
    /// condition itself is the signal.
    private func waitForElement(
        _ identifier: String, in host: NSView, where condition: (AnyObject) -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if let node = element(identifier, in: host), condition(node) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
