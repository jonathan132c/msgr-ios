import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import SwiftUI
import UIKit
import XCTest

/// MSGR-17.12-IOS: the production conversation screen opened in a real `UIWindow` with real UIKit and the real
/// `SecureContainer` (`.msgrSensitiveScreen(.conversation)`), over a real encrypted temp database holding a LONG
/// history (80 messages over several days, gaps over 2 h so the MSGR-34.2-IOS time labels render), once with Block
/// screenshots on and once off, WITHOUT ever touching the composer. It asserts on MEASURED layout, never on element
/// presence (the accessibility tree reports frames even when a secure canvas draws nothing): the newest message's
/// laid-out frame lies inside the message list's measured frame once the screen is up, and with blocking on the hosted
/// view really sits in the secure canvas, so the run exercised it.
///
/// Root cause (found on a device 2026-12-14, fixed on main by msgr-ios #290, 7732b52e): MSGR-34.2-IOS put each long
/// pause's day-and-time label beside its bubble as a second, optional child of the message list's `ForEach` element, so
/// the lazy stack's children no longer matched its rows one to one. On a long history (a 982-message chat with 50
/// labels) the stack measured only its 1 pt sentinel, sized every child at 1 pt and realized none of them, so the list
/// opened blank until a composer tap forced a relayout. #290 makes each row ONE `VStack(spacing: 0)` holding the
/// optional label and the bubble; this file pins that and does not change it.
///
/// The simulator lays the same list out correctly, so these tests do NOT reproduce the blank. They are the simulator
/// half only: a long history with time labels, the composer never touched, the secure canvas exercised. The blank
/// itself is proven by docs/manual-tests.md's MSGR-17.12-IOS device step: the secure canvas is composited only on
/// hardware, and a simulator or `XCUIScreen` capture of it is blank by design. Independently, the compact screen's tree
/// no longer carries the MSGR-32.5-IOS wrapper (`ConversationInspectorHostTests`).
@MainActor
final class ConversationOpenRegressionTests: XCTestCase {
    private var window: UIWindow?
    private var directory: URL?
    private var model: ConversationModel?

    private static let conversationID = "long-history"
    private static let messageCount = 80

    override func tearDown() async throws {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        model?.stop()
        model = nil
        window?.isHidden = true
        window = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Every third message follows a gap over 2 h; the rest follow within a minute. The newest is returned.
    private func seedLongHistory(into database: MsgrDatabase) throws -> String {
        let conversations = ConversationStore(database: database)
        try conversations.insertConversation(
            NewConversation(
                id: Self.conversationID, kind: .direct, title: "Long history", recipientAci: UUID().uuidString
            )
        )
        var timestamp: Int64 = 1_760_000_000_000
        var newest = ""
        for index in 0 ..< Self.messageCount {
            timestamp += index % 3 == 0 ? 3 * 3_600_000 : 60000
            let outgoing = index % 2 == 0
            newest = "long-history-\(index)"
            try conversations.insertMessage(NewMessage(
                id: newest,
                conversationID: Self.conversationID,
                timestamp: timestamp,
                body: "Message \(index): a line long enough to be a real bubble in the list.",
                senderAci: outgoing ? nil : UUID().uuidString,
                direction: outgoing ? .outgoing : .incoming,
                status: outgoing ? .read : nil
            ))
        }
        return newest
    }

    /// Opens the screen with `blocksScreenshots`, waits on the probe for the newest row, and checks it is on screen.
    private func openAndMeasure(blocksScreenshots: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationOpenRegressionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        let newestID = try seedLongHistory(into: database)
        let model = ConversationModel(
            conversationID: Self.conversationID, makeStore: { MessageStore(database: database) },
            messaging: NoopConversationMessaging()
        )
        self.model = model

        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            ConversationView(model: model, onBack: {}, onCamera: nil)
        }
        .environment(\.msgrBlockScreenshots, blocksScreenshots))
        window.makeKeyAndVisible()
        self.window = window

        let newestRow = "conversation-row-\(newestID)"
        await waitForProbe("the newest message is laid out wholly inside the list's visible frame") {
            guard let list = MsgrTestProbe.frames["conversation-messages"],
                  let row = MsgrTestProbe.frames[newestRow] else { return false }
            return row.height > 0 && Self.liesInside(row, list)
        }
        let list = try XCTUnwrap(MsgrTestProbe.frames["conversation-messages"])
        let row = try XCTUnwrap(MsgrTestProbe.frames[newestRow], "the newest message was never laid out")
        XCTAssertGreaterThan(row.height, 0)
        XCTAssertTrue(Self.liesInside(row, list), "the newest row \(row) is not inside the list \(list)")
        XCTAssertGreaterThan(list.height, 200, "the message list has no room")
        XCTAssertNil(MsgrTestProbe.frames["conversation-inspector"], "an inspector was drawn on the compact screen")
        // The hosted view's superview is the container's own view, or (blocking on) the secure canvas.
        let secure = try XCTUnwrap(secureHostingController(in: window), "the conversation has no SecureContainer")
        let hosted = try XCTUnwrap(secure.children.first, "the SecureContainer hosts nothing")
        XCTAssertEqual(
            hosted.view.superview !== secure.view, blocksScreenshots,
            "the hosted conversation is in the secure canvas exactly when screenshots are blocked"
        )
    }

    /// The whole row frame lies inside the list's frame; half a point of slack absorbs only pixel rounding, so a row
    /// clipped by the list's edge still fails.
    private static func liesInside(_ row: CGRect, _ list: CGRect) -> Bool {
        list.insetBy(dx: -0.5, dy: -0.5).contains(row)
    }

    /// The `SecureHostingController` (generic, so found by name) the conversation's `SecureContainer` made.
    private func secureHostingController(in window: UIWindow) -> UIViewController? {
        func find(_ controller: UIViewController) -> UIViewController? {
            if String(describing: type(of: controller)).hasPrefix("SecureHostingController") {
                return controller
            }
            for child in controller.children {
                if let found = find(child) {
                    return found
                }
            }
            return nil
        }
        return window.rootViewController.flatMap(find)
    }

    func testALongConversationOpensWithItsNewestMessageVisibleWhileScreenshotsAreBlocked() async throws {
        try await openAndMeasure(blocksScreenshots: true)
    }

    func testALongConversationOpensWithItsNewestMessageVisibleWhileScreenshotsAreAllowed() async throws {
        try await openAndMeasure(blocksScreenshots: false)
    }
}
