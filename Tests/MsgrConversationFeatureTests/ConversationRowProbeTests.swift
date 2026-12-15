import AppKit
import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-11.270-IOS: the DEBUG row probe (MSGR-17.12-IOS) measures only the NEWEST row, the one
/// `ConversationOpenRegressionTests` reads, so no other row carries a `GeometryReader` that runs `onChange(of: frame)`
/// on every scroll frame. The assertions read the measured frame registry (`MsgrTestProbe.frames`), never the
/// accessibility tree.
///
/// Red proof of record: with the pre-fix call site (`.msgrTestFrame("conversation-row-\(row.id)")` on every row),
/// `testOnlyTheNewestRowIsMeasured` fails because every laid-out fixture row records a frame, and
/// `testANewNewestRowTakesOverTheProbe` fails because the old newest row keeps its key.
@MainActor
final class ConversationRowProbeTests: XCTestCase {
    private static let rowPrefix = "conversation-row-"

    private var window: NSWindow?
    private var directory: URL?
    private var conversation: ConversationModel?
    private var database: MsgrDatabase?
    private var calendar = Calendar(identifier: .gregorian)

    override func setUp() async throws {
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    }

    override func tearDown() async throws {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        conversation?.stop()
        conversation = nil
        window?.close()
        window = nil
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Waits on the probe's own change signal, bounded; false when the condition never held.
    private func probeHolds(_ description: String, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let expectation = expectation(description: description)
        let waiter = ProbeWaiter(condition: condition, expectation: expectation)
        MsgrTestProbe.onChange = { waiter.check() }
        waiter.check()
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 10)
        MsgrTestProbe.onChange = nil
        return result == .completed
    }

    private func rowKeys() -> Set<String> {
        Set(MsgrTestProbe.frames.keys.filter { $0.hasPrefix(Self.rowPrefix) })
    }

    /// The seeded conversation hosted at 360 x 820, loaded and showing its newest row.
    private func hostConversation() async throws -> (model: ConversationModel, newestID: String) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationRowProbeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        self.database = database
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

        await waitUntil("the conversation loads") { model.phase == .ready && model.rows.last != nil }
        let newestID = try XCTUnwrap(model.rows.last?.id)
        let drawn = await probeHolds("the newest row and the list are measured") {
            MsgrTestProbe.frames[Self.rowPrefix + newestID] != nil
                && MsgrTestProbe.frames["conversation-messages"] != nil
        }
        XCTAssertTrue(drawn, "the newest row was never measured")
        return (model, newestID)
    }

    func testOnlyTheNewestRowIsMeasured() async throws {
        let (model, newestID) = try await hostConversation()
        XCTAssertGreaterThan(model.rows.count, 1, "the fixture must have more rows than the probed one")

        XCTAssertEqual(rowKeys(), [Self.rowPrefix + newestID], "a row other than the newest is measured")
        let row = try XCTUnwrap(MsgrTestProbe.frames[Self.rowPrefix + newestID])
        let list = try XCTUnwrap(MsgrTestProbe.frames["conversation-messages"])
        XCTAssertGreaterThan(row.height, 0, "the newest row has no measured height")
        XCTAssertTrue(list.insetBy(dx: -0.5, dy: -0.5).contains(row), "the newest row lies outside the message list")
    }

    func testANewNewestRowTakesOverTheProbe() async throws {
        let (model, oldID) = try await hostConversation()
        let database = try XCTUnwrap(database)
        let newID = "mara-okafor-row-probe-newest"
        let timestamp = ConversationFixture.milliseconds(ConversationFixture.at(calendar, hour: 15, minute: 30))
        try ConversationStore(database: database).insertMessage(
            NewMessage(
                id: newID, conversationID: ConversationFixture.conversationID, timestamp: timestamp,
                body: "A newer message", direction: .outgoing, status: .delivered
            )
        )

        await waitUntil("the new message is the newest row") { model.rows.last?.id == newID }
        let handedOver = await probeHolds("the probe moves from the old newest row to the new one") {
            MsgrTestProbe.frames[Self.rowPrefix + newID] != nil && MsgrTestProbe.frames[Self.rowPrefix + oldID] == nil
        }
        XCTAssertTrue(handedOver, "the old newest row kept its measured frame, or the new one was never measured")
        XCTAssertEqual(rowKeys(), [Self.rowPrefix + newID])
    }
}
