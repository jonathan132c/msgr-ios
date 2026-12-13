import AppKit
import GameController
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-32.3-IOS AC3 (and the hosted half of AC1 / AC2 / AC4) on the production views: `SplitShellView` hosted at the
/// artboard's size over a seeded encrypted store, driven through the EXACT closures the four hidden shortcut buttons
/// hold (`MsgrTestProbe.activate("shortcut-…")`) and read back from what the views rendered. The key events themselves
/// (Return, Shift-Return, ⌘ + a key) are proven by `IPadKeyboardShortcutsUITests` on a simulator. Every wait is on the
/// effect's own signal and bounded.
@MainActor
final class SplitChatsKeyboardTests: XCTestCase {
    private var host: SplitChatsHost?
    private var screen: ScreenComposerHost?

    override func tearDown() async throws {
        host?.tearDown()
        host = nil
        screen?.tearDown()
        screen = nil
    }

    private func started(attached: Bool? = nil) async throws -> SplitChatsHost {
        let monitor = attached.map { value in HardwareKeyboardMonitor(center: NotificationCenter()) { value } }
        let host = try SplitChatsHost(hardwareKeyboard: monitor)
        self.host = host
        await waitForSplit("the split view lays out its columns and the seven rows") {
            MsgrTestProbe.frames["split-chat-list-column"] != nil
                && MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
        }
        return host
    }

    private func waitForRows() async {
        await waitForSplit("the chat list column lists the seven rows") {
            MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
        }
    }

    private func open(_ conversationID: String, in host: SplitChatsHost) async {
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-\(conversationID)"), "no \(conversationID) row to choose")
        await waitForSplit("\(conversationID)'s composer is drawn") {
            host.shown(conversationID) != nil && MsgrTestProbe.frames["conversation-composer-field"] != nil
        }
    }

    // MARK: - ⌘[ / ⌘] / ⌘N / ⌘F run through the shell

    func testTheFourShortcutsRegisterTheirActionsOnce() async throws {
        _ = try await started()
        await waitForSplit("the four commands are registered") {
            ChatListKeyboardShortcut.allCases.allSatisfy { MsgrTestProbe.actions[$0.probeID] != nil }
        }
    }

    func testNextAndPreviousChatSelectTheNeighbouringRowAndTheColumnFollows() async throws {
        let host = try await started()
        await open("dad", in: host)

        XCTAssertTrue(MsgrTestProbe.activate("shortcut-next-chat"))
        await waitForSplit("Family is chosen") { host.state.selectedConversationID == "family" }
        await waitForSplit("the column shows Family") { host.shown("family") != nil }

        XCTAssertTrue(MsgrTestProbe.activate("shortcut-previous-chat"))
        await waitForSplit("Dad is chosen again") { host.state.selectedConversationID == "dad" }
        XCTAssertTrue(MsgrTestProbe.activate("shortcut-previous-chat"))
        await waitForSplit("Tenants Union is chosen") { host.state.selectedConversationID == "tenants-union" }
        await waitForSplit("the column shows Tenants Union") { host.shown("tenants-union") != nil }
    }

    func testWithNoChatOpenNextPicksTheFirstRowAndPreviousTheLast() async throws {
        let host = try await started()
        XCTAssertNil(host.state.selectedConversationID)
        XCTAssertTrue(MsgrTestProbe.activate("shortcut-previous-chat"))
        await waitForSplit("the last row is chosen") { host.state.selectedConversationID == "priya-lal" }
    }

    func testTheListEndsClampInsteadOfWrapping() async throws {
        let host = try await started()
        await open("priya-lal", in: host)
        XCTAssertTrue(MsgrTestProbe.activate("shortcut-next-chat"))
        XCTAssertEqual(host.state.selectedConversationID, "priya-lal", "⌘] wrapped past the last row")
    }

    func testNewMessageOpensTheNewMessageSheet() async throws {
        let host = try await started()
        XCTAssertNil(host.state.chatsSheet)
        XCTAssertTrue(MsgrTestProbe.activate("shortcut-new-message"))
        XCTAssertEqual(host.state.chatsSheet, .newMessage)
    }

    func testSearchPopsTheColumnToItsRootAndFocusesTheField() async throws {
        let host = try await started()
        XCTAssertTrue(MsgrTestProbe.activate("chats-message-request"))
        await waitForSplit("the Message requests list is pushed") { host.state.chatsColumnPath == [.requests] }

        XCTAssertTrue(MsgrTestProbe.activate("shortcut-search"))
        XCTAssertEqual(host.state.chatsColumnPath, [], "⌘F left a pushed screen over the search field")
        await waitForSplit("the search field takes focus") { MsgrTestProbe.values["chats-search-focused"] == "true" }
    }

    /// The two-column fallback (the unfolded Duo's 669 pt, MSGR-32.11-IOS) pushes the open conversation over the list
    /// root, so ⌘F must close it too or the focused field stays covered.
    func testSearchInTheTwoColumnFallbackClosesTheOpenConversationAndFocusesTheField() async throws {
        let host = try SplitChatsHost(size: CGSize(width: 669, height: 951))
        self.host = host
        await waitForSplit("the fallback lists the seven rows") {
            MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
        }
        XCTAssertNil(MsgrTestProbe.frames["split-conversation-column"], "669 pt laid out a conversation column")
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-dad"))
        await waitForSplit("Dad is pushed over the list") { host.shown("dad") != nil }

        XCTAssertTrue(MsgrTestProbe.activate("shortcut-search"))
        XCTAssertEqual(host.state.chatPath, [], "⌘F left the conversation pushed over the search field")
        await waitForSplit("the search field takes focus") { MsgrTestProbe.values["chats-search-focused"] == "true" }
    }

    // MARK: - Tooltip and ⌘F hint

    func testTheNewMessageTooltipReadsTheArtboardsTitle() async throws {
        _ = try await started()
        await waitForSplit("the tooltip is recorded") { MsgrTestProbe.values["chats-new-message-tooltip"] != nil }
        XCTAssertEqual(MsgrTestProbe.values["chats-new-message-tooltip"], "New message (⌘N)")
    }

    func testTheSearchFieldEndsInTheCommandFChip() async throws {
        _ = try await started()
        await waitForSplit("the chip is measured") {
            MsgrTestProbe.frames["chats-search-hint"] != nil && MsgrTestProbe.frames["chats-search-field"] != nil
        }
        let field = try XCTUnwrap(MsgrTestProbe.frames["chats-search-field"])
        let hint = try XCTUnwrap(MsgrTestProbe.frames["chats-search-hint"])
        XCTAssertTrue(
            field.insetBy(dx: -1, dy: -1).contains(hint), "the chip is outside the field: \(hint) in \(field)"
        )
        XCTAssertGreaterThan(hint.minX, field.midX, "the chip is not at the field's trailing end")
        XCTAssertEqual(hint.maxX, field.maxX - 14, accuracy: 1, "the chip is not 14 pt inside the field's edge")
    }

    // MARK: - "Return to send" hint

    func testTheReturnHintShowsInsideTheComposerWhileAKeyboardIsAttached() async throws {
        let host = try await started(attached: true)
        await open("dad", in: host)
        await waitForSplit("the hint is measured") { MsgrTestProbe.frames["conversation-return-hint"] != nil }
        let composer = try XCTUnwrap(MsgrTestProbe.frames["conversation-composer-field"])
        let hint = try XCTUnwrap(MsgrTestProbe.frames["conversation-return-hint"])
        let column = try XCTUnwrap(MsgrTestProbe.frames["split-conversation-column"])
        XCTAssertTrue(
            composer.insetBy(dx: -1, dy: -1).contains(hint), "the hint is outside the field: \(hint) in \(composer)"
        )
        XCTAssertTrue(column.contains(hint))
        XCTAssertGreaterThan(hint.minX, composer.midX, "the hint is not after the text")
    }

    /// The iPad Pro 11-inch in portrait keeps three columns with a 246 pt conversation column: no room for the hint and
    /// a 44 pt field, so the hint gives way and the field keeps the width it has without a keyboard.
    func testTheHintGivesWayInTheNarrowestThreeColumnLayout() async throws {
        let size = CGSize(width: 834, height: 1194)
        let detachedHost = try SplitChatsHost(hardwareKeyboard: HardwareKeyboardMonitor(center: NotificationCenter()) {
            false
        }, size: size)
        host = detachedHost
        await waitForRows()
        await open("dad", in: detachedHost)
        let detachedWidth = try XCTUnwrap(MsgrTestProbe.frames["conversation-composer-field"]).width
        detachedHost.tearDown()
        host = nil

        let attachedHost = try SplitChatsHost(hardwareKeyboard: HardwareKeyboardMonitor(center: NotificationCenter()) {
            true
        }, size: size)
        host = attachedHost
        await waitForRows()
        await open("dad", in: attachedHost)
        let column = try XCTUnwrap(MsgrTestProbe.frames["split-conversation-column"])
        XCTAssertLessThan(column.width, 300, "834 pt did not give the narrow three-column layout: \(column)")
        XCTAssertNil(MsgrTestProbe.frames["conversation-return-hint"], "the hint squeezed the field in \(column)")
        let attachedWidth = try XCTUnwrap(MsgrTestProbe.frames["conversation-composer-field"]).width
        XCTAssertEqual(attachedWidth, detachedWidth, accuracy: 1)
    }

    func testTheHintIsAbsentWithNoKeyboardAndTheFieldFillIsTheSameSize() async throws {
        let attachedHost = try await started(attached: true)
        await open("dad", in: attachedHost)
        await waitForSplit("the hint is measured") { MsgrTestProbe.frames["conversation-return-hint"] != nil }
        let attachedWidth = try XCTUnwrap(MsgrTestProbe.frames["conversation-composer-field"]).width
        attachedHost.tearDown()
        host = nil

        let detached = try await started(attached: false)
        await open("dad", in: detached)
        XCTAssertNil(MsgrTestProbe.frames["conversation-return-hint"], "the hint showed without a keyboard")
        let detachedWidth = try XCTUnwrap(MsgrTestProbe.frames["conversation-composer-field"]).width
        XCTAssertEqual(detachedWidth, attachedWidth, accuracy: 1, "the field width must not depend on the hint")
    }

    func testTheHintFollowsTheMonitorLiveWhenAKeyboardIsAttachedOrDetached() async throws {
        let center = NotificationCenter()
        let keyboard = KeyboardSwitch()
        let monitor = HardwareKeyboardMonitor(center: center) { keyboard.isOn }
        let host = try SplitChatsHost(hardwareKeyboard: monitor)
        self.host = host
        await waitForSplit("the columns lay out with the rows") {
            MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
        }
        await open("dad", in: host)
        XCTAssertNil(MsgrTestProbe.frames["conversation-return-hint"])

        keyboard.isOn = true
        center.post(name: .GCKeyboardDidConnect, object: nil)
        await waitForSplit("the hint appears") { MsgrTestProbe.frames["conversation-return-hint"] != nil }

        keyboard.isOn = false
        center.post(name: .GCKeyboardDidDisconnect, object: nil)
        await waitForSplit("the hint goes") { MsgrTestProbe.frames["conversation-return-hint"] == nil }
    }

    func testTheCompactScreenShowsNoHintEvenWithAKeyboardAttached() async throws {
        let screen = try ScreenComposerHost(attached: true)
        self.screen = screen
        await waitForSplit("the compact composer is drawn") {
            MsgrTestProbe.frames["conversation-composer-field"] != nil
        }
        XCTAssertNil(MsgrTestProbe.frames["conversation-return-hint"], "the compact screen drew the hint")
    }
}

/// A keyboard the fake probe reads.
private final class KeyboardSwitch {
    var isOn = false
}

/// The conversation screen hosted with the DEFAULT chrome (`.screen`, the compact layout's) and the keyboard signal on:
/// the compact composer must not change.
@MainActor
private final class ScreenComposerHost {
    private let directory: URL
    private let window: NSWindow
    private let model: ConversationModel

    init(attached: Bool) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenComposerHost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        try ChatListFixture.seedSplitView(
            into: ConversationStore(database: database), now: SplitChatsHost.now, calendar: SplitChatsHost.calendar
        )
        let now = SplitChatsHost.now
        let calendar = SplitChatsHost.calendar
        model = ConversationModel(
            conversationID: "dad", makeStore: { MessageStore(database: database) },
            messaging: NoopConversationMessaging(), now: { now }, calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX")
        )
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
        let model = model
        let host = NSHostingView(
            rootView: NavigationStack {
                ConversationScreen(
                    conversationID: "dad", makeModel: { _ in model }, onBack: {}, onVisibility: { _, _ in }
                )
            }
            .environment(\.msgrHardwareKeyboardAttached, attached)
            .environment(\.msgrBlockScreenshots, false)
            .frame(width: 600, height: 700)
        )
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 700), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    func tearDown() {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        model.stop()
        window.close()
        try? FileManager.default.removeItem(at: directory)
    }
}
