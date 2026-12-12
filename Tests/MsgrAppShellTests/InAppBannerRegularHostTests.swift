import AppKit
import Foundation
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import XCTest

/// The banner card's rendered frames, observable so a wait follows the card appearing.
@MainActor @Observable
private final class BannerFrames {
    private(set) var frames: [String: CGRect] = [:]

    func record(_ latest: [String: CGRect]) {
        frames = latest
    }

    var card: CGRect? {
        frames["card"].flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// MSGR-32.10-IOS: the production `AdaptiveShellView` plus `InAppBannerOverlay` hosted in an AppKit window
/// (borderless, so `.global` frames start at the content's origin) with the size class overridden through the
/// environment, over a real encrypted temp database seeded with the split view artboard. The banner model is the real
/// one on a hand clock that is never advanced: a banner that is absent was suppressed, never expired. The card is
/// measured at rest through the DEBUG Reduce Motion seam. The app-hosted `InAppBannerRegularWidthTests` is the proof
/// of record at a real UIKit trait.
@MainActor
final class InAppBannerRegularHostTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var rig: Rig?

    override func setUp() async throws {
        InAppBannerMotion.uiTestReducesMotion = true
    }

    override func tearDown() async throws {
        InAppBannerMotion.uiTestReducesMotion = false
        rig?.tearDown()
        rig = nil
    }

    func testRegularCardMeasures440() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        await rig.show("dad")
        let card = try XCTUnwrap(rig.frames.card)
        XCTAssertEqual(card.width, 440, accuracy: 0.5, "pre-fix this is 1160: the phone card across the window")
    }

    func testRegularCardCentredAtArtboardTop() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        await rig.show("dad")
        let card = try XCTUnwrap(rig.frames.card)
        XCTAssertEqual(card.midX, 590, accuracy: 0.5)
        XCTAssertEqual(card.minX, 370, accuracy: 0.5)
        XCTAssertEqual(card.maxX, 810, accuracy: 0.5)
        XCTAssertEqual(card.minY, 28, accuracy: 0.5)
    }

    func testCompactCardUnchanged() async throws {
        let rig = try makeRig(size: CGSize(width: 390, height: 844), sizeClass: .compact)
        await rig.show("dad")
        let card = try XCTUnwrap(rig.frames.card)
        XCTAssertEqual(card.minX, 10, accuracy: 0.5)
        XCTAssertEqual(card.width, 370, accuracy: 0.5)
        XCTAssertEqual(card.minY, 54, accuracy: 0.5)
    }

    func testSuppressedForChatOpenInConversationColumn() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        rig.state.selectConversation("mara-okafor")
        await waitForSplit("the open chat reaches the banner's context") {
            rig.model.context.visibleConversationID == "mara-okafor"
        }
        rig.receive("mara-okafor")
        await rig.model.settled()
        XCTAssertNil(rig.model.current, "a message for the chat open in the conversation column shows no banner")
        XCTAssertNil(rig.frames.card)
        // The same window and state still show a banner for another chat: the suppression is specific to the open one.
        await rig.show("dad")
        XCTAssertEqual(try XCTUnwrap(rig.frames.card).width, 440, accuracy: 0.5)
    }

    func testShownBannerDismissedWhenItsChatOpens() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        await rig.show("dad")
        XCTAssertEqual(rig.model.current?.conversationID, "dad")
        rig.state.selectConversation("dad")
        await waitForSplit("the banner for the chat that just opened is dismissed") {
            rig.model.context.visibleConversationID == "dad" && rig.model.current == nil
        }
        // The hand clock never moved: this was the context's dismissal, not the 4 s expiry or a tap.
        XCTAssertNil(rig.model.pendingExpiration)
    }

    func testShownOnSettingsDestination() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        rig.state.selectConversation("mara-okafor")
        await waitForSplit("the open chat reaches the banner's context") {
            rig.model.context.visibleConversationID == "mara-okafor"
        }
        rig.state.selection = .settings
        await waitForSplit("Settings is not a visible chat") { rig.model.context.visibleConversationID == nil }
        await rig.show("mara-okafor")
        XCTAssertEqual(try XCTUnwrap(rig.frames.card).width, 440, accuracy: 0.5)
    }

    private func makeRig(size: CGSize, sizeClass: UserInterfaceSizeClass) throws -> Rig {
        let rig = try Rig(size: size, sizeClass: sizeClass)
        self.rig = rig
        return rig
    }

    /// The hosted shell, the real banner model on a hand clock, and the files they own.
    @MainActor
    private final class Rig {
        let state = ShellState()
        let model: InAppBannerModel
        let frames = BannerFrames()
        private let chatList: ChatListModel
        private let log = ConversationModelLog()
        private let clock = InAppBannerTestClock()
        private let directory: URL
        private let window: NSWindow
        private var sent = 0

        init(size: CGSize, sizeClass: UserInterfaceSizeClass) throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("InAppBannerRegularHost-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            let database = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
            )
            let calendar = InAppBannerRegularHostTests.calendar
            let now = ChatListFixture.artboardNow(calendar: calendar)
            try ChatListFixture.seedSplitView(into: ConversationStore(database: database), now: now, calendar: calendar)
            let locale = Locale(identifier: "en_US_POSIX")
            let chatList = ChatListModel(
                makeStore: { ConversationStore(database: database) }, now: { now }, calendar: calendar, locale: locale,
                sleep: { _ in }
            )
            self.chatList = chatList
            let log = log
            let destinations = ShellDestinations(
                chatList: chatList,
                makeConversation: { conversationID in
                    log.record(
                        ConversationModel(
                            conversationID: conversationID, makeStore: { MessageStore(database: database) },
                            messaging: NoopConversationMessaging(), now: { now }, calendar: calendar, locale: locale
                        )
                    )
                }
            )
            let model = InAppBannerModel(clock: clock.clock)
            model.updateContext(InAppBannerContext(active: true, tabsVisible: true, requiresAuthentication: false))
            self.model = model
            let frames = frames
            // The production shell (routes off: nothing reaches the host's store) with the production overlay on top.
            let root = AdaptiveShellView(
                state: state, destinations: destinations, inAppBanner: model, routesExternalEvents: false
            )
            .overlay(alignment: .top) {
                InAppBannerOverlay(model: model, onLayout: { frames.record($0) })
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .environment(\.msgrBlockScreenshots, false)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            let host = NSHostingView(rootView: root)
            window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
        }

        func tearDown() {
            model.dismiss()
            chatList.stop()
            for conversation in log.models {
                conversation.stop()
            }
            window.close()
            try? FileManager.default.removeItem(at: directory)
        }

        /// Starts a message for `conversationID` through the model's own path (lookup, revalidate, decision).
        func receive(_ conversationID: String) {
            sent += 1
            let messageID = "banner-\(sent)"
            let message = InAppBannerMessage(
                messageID: messageID, conversationID: conversationID, title: "Dad", preview: "Call when you can"
            )
            let model = model
            model.receive(messageID: messageID, lookup: { (message, true) }, revalidate: { model.context })
        }

        /// Receives a message and waits, bounded, until the card has laid out.
        func show(_ conversationID: String, file: StaticString = #filePath, line: UInt = #line) async {
            receive(conversationID)
            await model.settled()
            let frames = frames
            let laidOut = XCTestExpectation(description: "the banner card laid out")
            laidOut.assertForOverFulfill = false
            let watcher = SplitWaiter(condition: { frames.card != nil }, expectation: laidOut)
            watcher.arm()
            let result = await XCTWaiter().fulfillment(of: [laidOut], timeout: 10)
            XCTAssertEqual(result, .completed, "the card never laid out", file: file, line: line)
        }
    }
}
