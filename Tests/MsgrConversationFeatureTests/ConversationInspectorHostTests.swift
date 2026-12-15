import AppKit
import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-17.12-IOS, the host's half: with the inspector off, `ConversationInspectorHost` returns the conversation's
/// content itself — no `HStack`, no wrapper — so the compact screen's tree is the one before MSGR-32.5-IOS wrapped
/// every conversation in an always-present `HStack` (one of the suspects of the conversation that opened blank on
/// iPhone; the cause itself is recorded in `ConversationOpenRegressionTests`).
///
/// The structural tests reflect the branch SwiftUI's `_ConditionalContent` stored in
/// `ConversationInspectorLayout.body` and assert on the payload's TYPE (it is the probe content, with no `HStack` in
/// its name), not on private labels alone. The hosted test measures the composer across the whole window and finds no
/// inspector frame.
///
/// Red proof of record: with the old always-on wrapper put back inside `ConversationInspectorLayout.body` (an `HStack`
/// holding `content` and, when on, `inspector()`, whatever `showsInspector` says), `swift test --filter
/// MsgrConversationFeatureTests.ConversationInspectorHostTests/testTheInspector` fails
/// `testTheInspectorOffReturnsTheContentUnwrapped` with ten failures, e.g. "a column with the switch off: the content
/// is wrapped in an HStack" and "the push placement with the switch off: the off branch is not the content itself".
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

    private func assertUnwrapped(_ chrome: ConversationChrome, _ name: String, line: UInt = #line) throws {
        XCTAssertFalse(chrome.showsInspector, name, line: line)
        let layout = ConversationInspectorLayout(content: Probe(), showsInspector: chrome.showsInspector) {
            Text("inspector")
        }
        let branch = try chosenBranch(layout.body)
        XCTAssertTrue(branch.payload is Probe, "\(name): the off branch is not the content itself", line: line)
        XCTAssertFalse(
            String(reflecting: type(of: branch.payload)).contains("HStack"),
            "\(name): the content is wrapped in an HStack", line: line
        )
    }

    func testTheInspectorOffReturnsTheContentUnwrapped() throws {
        let off = Binding.constant(false)
        let on = Binding.constant(true)
        try assertUnwrapped(.screen, "the compact screen")
        try assertUnwrapped(.column(chatInfo: nil), "a column with no Chat info switch")
        try assertUnwrapped(.column(chatInfo: off, infoPlacement: .inspector), "a column with the switch off")
        try assertUnwrapped(.column(chatInfo: on, infoPlacement: .push), "the push placement with the switch on")
        try assertUnwrapped(.column(chatInfo: off, infoPlacement: .push), "the push placement with the switch off")
    }

    func testTheInspectorOnLaysOutTheHStack() throws {
        let chrome = ConversationChrome.column(chatInfo: .constant(true), infoPlacement: .inspector)
        XCTAssertTrue(chrome.showsInspector)
        let layout = ConversationInspectorLayout(content: Probe(), showsInspector: chrome.showsInspector) {
            Text("inspector")
        }
        let branch = try chosenBranch(layout.body)
        XCTAssertFalse(branch.payload is Probe)
        XCTAssertTrue(
            String(reflecting: type(of: branch.payload)).contains("HStack"),
            "the inspector on did not lay the content and the panel side by side"
        )
    }

    // MARK: - Hosted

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
