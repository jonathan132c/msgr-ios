import AppKit
import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import XCTest

/// The Chat info switch a hosted test flips, observable so the layout re-renders when it is written.
@MainActor @Observable
private final class InspectorSwitch {
    var on = false
}

/// MSGR-17.12-IOS, the host's half: on the compact screen `ConversationInspectorHost` returns the conversation's
/// content itself — no `HStack`, no wrapper — so its tree is the one before MSGR-32.5-IOS wrapped every conversation
/// in an always-present `HStack` (one of the suspects of the conversation that opened blank on iPhone; the cause
/// itself is recorded in `ConversationOpenRegressionTests`). An iPad column with the inspector off holds the content
/// in `ConversationInspectorRow`, never an `HStack`, at the same structural position the open inspector keeps it, so
/// a toggle never rebuilds the conversation.
///
/// The structural tests reflect the branch SwiftUI's `_ConditionalContent` stored in
/// `ConversationInspectorLayout.body` and assert on the payload's TYPE (the probe content itself on the screen, a
/// row with no `HStack` in its name in a column), not on private labels alone. The hosted tests measure the composer
/// across the whole window, and hold one stateful content across an open and a close of the inspector.
///
/// Red proof of record: with the old always-on wrapper put back inside `ConversationInspectorLayout.body` (an `HStack`
/// holding `content` and, when on, `inspector()`, whatever `showsInspector` says), `swift test --filter
/// MsgrConversationFeatureTests.ConversationInspectorHostTests/testTheInspector` fails
/// `testTheInspectorOffReturnsTheContentUnwrapped` ("the compact screen: the off branch is not the content itself")
/// and `testAColumnWithTheInspectorOffHasNoHStack`; with review round 1's `if showsInspector { HStack { content;
/// inspector() } } else { content }` body, `testTogglingTheInspectorKeepsTheConversationsIdentity` fails "opening the
/// inspector rebuilt the conversation" and "closing the inspector rebuilt the conversation".
@MainActor
final class ConversationInspectorHostTests: XCTestCase {
    /// A recognizable content type: the off branch must hand back exactly this, not a view that contains it.
    private struct Probe: View {
        var body: some View {
            Text("conversation")
        }
    }

    private var window: NSWindow?
    private var directory: URL?
    private var conversation: ConversationModel?

    override func setUp() async throws {
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
    }

    override func tearDown() async throws {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        conversation?.stop()
        conversation = nil
        window?.close()
        window = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The payload of the `_ConditionalContent` branch the layout's body chose, with the branch's label.
    private func chosenBranch(_ body: some View) throws -> (label: String, payload: Any) {
        let storage = try XCTUnwrap(Mirror(reflecting: body).children.first, "no _ConditionalContent storage").value
        let branch = try XCTUnwrap(Mirror(reflecting: storage).children.first, "no active branch")
        return (branch.label ?? "", branch.value)
    }

    /// The branch the production rule (`ConversationInspectorLayout(content:chrome:)`) chose for `chrome`.
    private func branch(for chrome: ConversationChrome) throws -> (label: String, payload: Any) {
        let layout = ConversationInspectorLayout(content: Probe(), chrome: chrome) {
            Text("inspector")
        }
        return try chosenBranch(layout.body)
    }

    private func assertInRowWithoutHStack(_ chrome: ConversationChrome, _ name: String, line: UInt = #line) throws {
        let payload = try branch(for: chrome).payload
        let typeName = String(reflecting: type(of: payload))
        XCTAssertFalse(payload is Probe, "\(name): the column's content is not in the row", line: line)
        XCTAssertTrue(
            typeName.contains("ConversationInspectorRow"), "\(name): the content is not in the row", line: line
        )
        XCTAssertFalse(typeName.contains("HStack"), "\(name): the content is wrapped in an HStack", line: line)
    }

    func testTheInspectorOffReturnsTheContentUnwrapped() throws {
        XCTAssertFalse(ConversationChrome.screen.showsInspector)
        let payload = try branch(for: .screen).payload
        XCTAssertTrue(payload is Probe, "the compact screen: the off branch is not the content itself")
        XCTAssertFalse(
            String(reflecting: type(of: payload)).contains("HStack"), "the compact screen: the content is in an HStack"
        )
    }

    func testAColumnWithTheInspectorOffHasNoHStack() throws {
        let off = Binding.constant(false)
        let on = Binding.constant(true)
        for (chrome, name) in [
            (ConversationChrome.column(chatInfo: nil), "a column with no Chat info switch"),
            (.column(chatInfo: off, infoPlacement: .inspector), "a column with the switch off"),
            (.column(chatInfo: on, infoPlacement: .push), "the push placement with the switch on"),
            (.column(chatInfo: off, infoPlacement: .push), "the push placement with the switch off"),
        ] {
            XCTAssertFalse(chrome.showsInspector, name)
            try assertInRowWithoutHStack(chrome, name)
        }
    }

    func testTheInspectorOnLaysOutTheSameRow() throws {
        let chrome = ConversationChrome.column(chatInfo: .constant(true), infoPlacement: .inspector)
        XCTAssertTrue(chrome.showsInspector)
        try assertInRowWithoutHStack(chrome, "the inspector on")
    }

    // MARK: - Hosted

    /// A content with its own `@State`: a new instance id means SwiftUI rebuilt the subtree (so a scrolled message
    /// list would be back at its newest message), the same id that it only re-rendered.
    private struct StatefulProbe: View {
        @State private var instance = UUID().uuidString

        var body: some View {
            Text("conversation")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .msgrTestValue("probe-content-instance", instance)
                .msgrTestFrame("probe-content")
        }
    }

    private struct ToggleHost: View {
        let toggle: InspectorSwitch

        var body: some View {
            ConversationInspectorLayout(
                content: StatefulProbe(),
                chrome: .column(chatInfo: .constant(toggle.on), infoPlacement: .inspector)
            ) {
                Text("inspector")
                    .frame(width: 120)
                    .frame(maxHeight: .infinity)
                    .msgrTestFrame("probe-inspector")
            }
        }
    }

    private func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
        let expectation = expectation(description: description)
        let waiter = ProbeWaiter(condition: condition, expectation: expectation)
        MsgrTestProbe.onChange = { waiter.check() }
        waiter.check()
        await fulfillment(of: [expectation], timeout: 10)
        MsgrTestProbe.onChange = nil
    }

    /// Review round 1 of MSGR-17.12-IOS: opening and closing Chat info must keep the conversation's identity (its
    /// scroll position, its `onAppear` work), so the content sits at ONE structural position whether or not the
    /// inspector shows. Red against the `if showsInspector { HStack { content; inspector } } else { content }` body:
    /// "opening the inspector rebuilt the conversation".
    func testTogglingTheInspectorKeepsTheConversationsIdentity() async throws {
        let toggle = InspectorSwitch()
        let hosting = NSHostingView(rootView: ToggleHost(toggle: toggle).frame(width: 600, height: 400))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        self.window = window

        await waitForProbe("the content is drawn") {
            MsgrTestProbe.values["probe-content-instance"] != nil && MsgrTestProbe.frames["probe-content"] != nil
        }
        let instance = try XCTUnwrap(MsgrTestProbe.values["probe-content-instance"])
        XCTAssertEqual(try XCTUnwrap(MsgrTestProbe.frames["probe-content"]).width, 600, accuracy: 0.5)

        toggle.on = true
        await waitForProbe("the inspector is laid out beside the content") {
            MsgrTestProbe.frames["probe-inspector"] != nil
                && (MsgrTestProbe.frames["probe-content"]?.width ?? 0) < 600
        }
        XCTAssertEqual(
            MsgrTestProbe.values["probe-content-instance"], instance, "opening the inspector rebuilt the conversation"
        )
        let inspector = try XCTUnwrap(MsgrTestProbe.frames["probe-inspector"])
        let content = try XCTUnwrap(MsgrTestProbe.frames["probe-content"])
        XCTAssertEqual(inspector.width, 120, accuracy: 0.5)
        XCTAssertEqual(content.width, 480, accuracy: 0.5, "the content does not take the room the inspector leaves")
        XCTAssertLessThanOrEqual(content.maxX, inspector.minX + 0.5, "the content runs under the inspector")

        toggle.on = false
        await waitForProbe("the inspector is gone and the content fills the window again") {
            MsgrTestProbe.frames["probe-inspector"] == nil
                && (MsgrTestProbe.frames["probe-content"]?.width ?? 0) > 599
        }
        XCTAssertEqual(
            MsgrTestProbe.values["probe-content-instance"], instance, "closing the inspector rebuilt the conversation"
        )
    }

    func testTheCompactConversationHasNoInspectorAndTheComposerSpansTheWindow() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationInspectorHostTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database), messages: messages, calendar: calendar
        )
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID, makeStore: { messages },
            messaging: RecordingMessaging(), calendar: calendar
        )
        conversation = model

        let root = NavigationStack { ConversationView(model: model, onBack: {}, onCamera: nil) }
            .frame(width: 360, height: 820)
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 360, height: 820), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        self.window = window

        await waitUntil("the conversation loads and the composer is drawn") {
            model.phase == .ready && MsgrTestProbe.frames["conversation-composer-bar"] != nil
        }
        let composer = try XCTUnwrap(MsgrTestProbe.frames["conversation-composer-bar"])
        // The bar keeps its own side padding (12 pt each side, 336 pt in 360); an inspector beside it would leave none.
        XCTAssertGreaterThanOrEqual(composer.width, 320, "the composer does not span the window")
        XCTAssertGreaterThanOrEqual(composer.maxX, 340, "the composer stops short of the window's trailing edge")
        XCTAssertNil(MsgrTestProbe.frames["conversation-inspector"], "an inspector was drawn with Chat info off")
    }
}
