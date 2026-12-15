import AppKit
import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
@testable import MsgrStorage
import SwiftUI
import XCTest

/// Re-checks a condition on every `MsgrTestProbe` change until it holds or the bound passes (a wait on the effect's own
/// signal, never a sleep).
@MainActor
private final class LockFeedbackProbeWaiter {
    private let condition: @MainActor () -> Bool
    private let expectation: XCTestExpectation
    private var done = false

    init(condition: @escaping @MainActor () -> Bool, expectation: XCTestExpectation) {
        self.condition = condition
        self.expectation = expectation
    }

    func check() {
        guard !done, condition() else { return }
        done = true
        expectation.fulfill()
    }
}

/// MSGR-33.16-IOS AC3: the banner is laid out ABOVE the composer and never hides it — measured, not merely present. The
/// production `ConversationLockSwitch` (the row between the message list and the composer) is hosted in a fixed AppKit
/// window; the probe frames of the banner and of the composer are read before and after the report arrives. A banner
/// drawn as an overlay would leave the composer present but covered, moved or resized — which these frames catch.
@MainActor
final class ConversationLockFeedbackLayoutTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var window: NSWindow?
    private var directory: URL?
    private var messages: MessageStore?
    private var conversation: ConversationModel?
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationLockFeedbackLayoutTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database), messages: messages, calendar: Self.calendar
        )
        self.messages = messages
    }

    override func tearDown() async throws {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        conversation?.stop()
        conversation = nil
        sleeper.cancelAll()
        window?.close()
        window = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The production lock switch (Block screenshots on, so the chat is not locked) over a flexible message area, in a
    /// `size` window.
    private func host(size: CGSize) async throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let clock = clock
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: RecordingMessaging(),
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        conversation = model
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        let content = VStack(spacing: 0) {
            ConversationLockSwitch(
                model: model, onCamera: nil, blockScreenshots: true,
                messages: Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            )
        }
        .frame(width: size.width, height: size.height)
        let hosting = NSHostingView(rootView: content)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        self.window = window
        return model
    }

    /// True once `condition` holds, false when the host never drew it within the bound (a host that draws blank
    /// offscreen FAILS the caller: a layout claim that was never measured must not pass, nor be skipped).
    private func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let expectation = expectation(description: description)
        let waiter = LockFeedbackProbeWaiter(condition: condition, expectation: expectation)
        MsgrTestProbe.onChange = { waiter.check() }
        waiter.check()
        let result = await XCTWaiter().fulfillment(of: [expectation], timeout: 10)
        MsgrTestProbe.onChange = nil
        return result == .completed
    }

    private func report(_ locked: Bool, at timestamp: Int64) throws {
        try XCTUnwrap(messages).applyScreenshotLockReport(
            peerAci: ConversationFixture.peerAci, deviceId: 1, locked: locked, timestamp: timestamp,
            guid: "g-\(timestamp)", receivedAt: 1
        )
    }

    private func assertAboveAndNeverHiding(size: CGSize) async throws {
        let model = try await host(size: size)
        let composerID = ConversationPresenter.composerIdentifier
        let bannerID = ConversationPresenter.screenshotLockFeedbackIdentifier
        let drawn = await waitForProbe("the composer is drawn") { MsgrTestProbe.frames[composerID] != nil }
        XCTAssertTrue(drawn, "this host drew no SwiftUI content, so nothing was measured")
        let before = try XCTUnwrap(MsgrTestProbe.frames[composerID])
        XCTAssertNil(MsgrTestProbe.frames[bannerID], "the banner is drawn with no report")

        try report(true, at: 100)
        let shown = await waitForProbe("the banner is drawn") { MsgrTestProbe.frames[bannerID] != nil }
        XCTAssertTrue(shown, "the banner was never drawn, so its frame was not measured")
        XCTAssertTrue(model.showsScreenshotLockFeedback)
        let banner = try XCTUnwrap(MsgrTestProbe.frames[bannerID])
        let composer = try XCTUnwrap(MsgrTestProbe.frames[composerID])

        XCTAssertLessThanOrEqual(banner.maxY, composer.minY + 0.5, "the banner is not above the composer")
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
        XCTAssertTrue(bounds.contains(composer), "the composer left the window: \(composer) in \(size)")
        XCTAssertTrue(bounds.contains(banner), "the banner left the window: \(banner) in \(size)")
        XCTAssertEqual(composer.height, before.height, accuracy: 0.5, "the banner resized the composer")
        XCTAssertEqual(composer.maxY, before.maxY, accuracy: 0.5, "the banner pushed the composer off its place")
        XCTAssertEqual(composer.width, before.width, accuracy: 0.5)
        XCTAssertGreaterThan(banner.height, 0)

        try report(false, at: 200)
        let gone = await waitForProbe("the banner is removed") { MsgrTestProbe.frames[bannerID] == nil }
        XCTAssertTrue(gone, "a newer false left the banner on screen")
        let after = try XCTUnwrap(MsgrTestProbe.frames[composerID])
        XCTAssertEqual(after.height, before.height, accuracy: 0.5)
        XCTAssertEqual(after.minY, before.minY, accuracy: 0.5, "the composer did not return to where it was")
    }

    func testTheBannerSitsAboveTheComposerAndNeverCoversIt() async throws {
        try await assertAboveAndNeverHiding(size: CGSize(width: 390, height: 600))
    }

    func testTheBannerStillNeverCoversTheComposerInAShortWindow() async throws {
        try await assertAboveAndNeverHiding(size: CGSize(width: 390, height: 420))
    }
}
