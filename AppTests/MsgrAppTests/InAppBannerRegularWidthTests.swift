@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import UIKit
import XCTest

/// The banner card's rendered frames, observable so a wait follows the card appearing.
@MainActor @Observable
private final class RenderedBanner {
    private(set) var frames: [String: CGRect] = [:]

    func record(_ latest: [String: CGRect]) {
        frames = latest
    }

    var card: CGRect? {
        frames["card"].flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// MSGR-32.10-IOS, the proof of record: the production `AdaptiveShellView` over a real encrypted temp database
/// seeded with the split view artboard, with the production `InAppBannerOverlay` (and so the real secure bar) on top,
/// in a real `UIWindow` whose horizontal size class is the literal UIKit trait override. The banner model is the real
/// one on a hand clock that is never advanced, so an absent banner was suppressed, never expired; the card is
/// measured at rest through the DEBUG Reduce Motion seam. Every wait is on an observed signal, bounded at 10 s.
@MainActor
final class InAppBannerRegularWidthTests: XCTestCase {
    private var rig: Rig?

    override func setUp() async throws {
        InAppBannerMotion.uiTestReducesMotion = true
    }

    override func tearDown() async throws {
        InAppBannerMotion.uiTestReducesMotion = false
        rig?.tearDown()
        rig = nil
    }

    func testRegularBannerIs440WideAndCentred() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        rig.state.selectConversation("mara-okafor")
        await waitForProbe("the open chat reaches the banner's context") {
            rig.model.context.visibleConversationID == "mara-okafor"
        }
        await rig.show("dad")
        let card = try XCTUnwrap(rig.rendered.card)
        attach(rig.rendered.frames, named: "rendered-banner-regular-frames")
        XCTAssertEqual(card.width, 440, accuracy: 0.5, "pre-fix this is 1160: the phone card across the window")
        XCTAssertEqual(card.midX, 590, accuracy: 0.5)
        XCTAssertEqual(card.minX, 370, accuracy: 0.5)
        XCTAssertEqual(card.maxX, 810, accuracy: 0.5)
        XCTAssertEqual(card.minY, 28, accuracy: 0.5)
        for target in ["open", "dismiss"] {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(rig.rendered.frames[target]).height, 44)
        }
    }

    func testNoBannerForTheChatOpenInTheConversationColumn() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        rig.state.selectConversation("mara-okafor")
        await waitForProbe("the open chat reaches the banner's context") {
            rig.model.context.visibleConversationID == "mara-okafor"
        }
        rig.receive("mara-okafor")
        await rig.model.settled()
        XCTAssertNil(rig.model.current, "a message for the chat open in the conversation column shows no banner")
        XCTAssertNil(rig.rendered.card)
        // The same window and state still show a banner for another chat: the suppression is specific to the open one.
        await rig.show("dad")
        XCTAssertEqual(try XCTUnwrap(rig.rendered.card).width, 440, accuracy: 0.5)
    }

    func testBannerShowingIsDismissedWhenItsChatOpensInTheColumn() async throws {
        let rig = try makeRig(size: CGSize(width: 1180, height: 820), sizeClass: .regular)
        await rig.show("dad")
        XCTAssertEqual(rig.model.current?.conversationID, "dad")
        rig.state.selectConversation("dad")
        await waitForProbe("the banner for the chat that just opened is dismissed") {
            rig.model.context.visibleConversationID == "dad" && rig.model.current == nil
        }
        // The hand clock never moved: this was the context's dismissal, not the 4 s expiry or a tap.
        XCTAssertNil(rig.model.pendingExpiration)
    }

    func testCompactHostGeometryUnchanged() async throws {
        let rig = try makeRig(size: CGSize(width: 390, height: 844), sizeClass: .compact)
        await rig.show("dad")
        let card = try XCTUnwrap(rig.rendered.card)
        attach(rig.rendered.frames, named: "rendered-banner-compact-host-frames")
        XCTAssertEqual(card.minX, 10, accuracy: 0.5)
        XCTAssertEqual(card.width, 370, accuracy: 0.5)
        XCTAssertEqual(card.minY, 54, accuracy: 0.5)
    }

    private func makeRig(size: CGSize, sizeClass: UIUserInterfaceSizeClass) throws -> Rig {
        let rig = try Rig(size: size, sizeClass: sizeClass)
        self.rig = rig
        return rig
    }

    private func attach(_ frames: [String: CGRect], named name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: frames.mapValues {
            ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height]
        }, options: [.prettyPrinted, .sortedKeys]) else { return }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The hosted shell and banner overlay, the real banner model on a hand clock, and the files they own.
    @MainActor
    private final class Rig {
        let state = ShellState()
        let model: InAppBannerModel
        let rendered = RenderedBanner()
        private let chatList: ChatListModel
        private let clock = InAppBannerTestClock()
        private let window: UIWindow
        private let directory: URL
        private var sent = 0

        init(size: CGSize, sizeClass: UIUserInterfaceSizeClass) throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("InAppBannerRegularWidth-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            let database = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
            )
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            let now = ChatListFixture.artboardNow(calendar: calendar)
            try ChatListFixture.seedSplitView(into: ConversationStore(database: database), now: now, calendar: calendar)
            let locale = Locale(identifier: "en_US_POSIX")
            let chatList = ChatListModel(
                makeStore: { ConversationStore(database: database) }, now: { now }, calendar: calendar, locale: locale,
                sleep: { _ in }
            )
            self.chatList = chatList
            let destinations = ShellDestinations(
                chatList: chatList,
                makeConversation: { conversationID in
                    ConversationModel(
                        conversationID: conversationID, makeStore: { MessageStore(database: database) },
                        messaging: NoopConversationMessaging(), now: { now }, calendar: calendar, locale: locale
                    )
                }
            )
            let model = InAppBannerModel(clock: clock.clock)
            model.updateContext(InAppBannerContext(active: true, tabsVisible: true, requiresAuthentication: false))
            self.model = model
            let rendered = rendered
            MsgrTestProbe.reset()
            MsgrTestProbe.isRecording = true
            // The production shell (routes off: nothing reaches the host app's store) with the production overlay.
            let root = AdaptiveShellView(
                state: state, destinations: destinations, inAppBanner: model, routesExternalEvents: false
            )
            .overlay(alignment: .top) {
                InAppBannerOverlay(model: model, onLayout: { rendered.record($0) })
            }
            .environment(\.msgrBlockScreenshots, false)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            window.traitOverrides.horizontalSizeClass = sizeClass
            window.rootViewController = UIHostingController(rootView: root)
            window.makeKeyAndVisible()
            self.window = window
        }

        func tearDown() {
            MsgrTestProbe.isRecording = false
            MsgrTestProbe.onChange = nil
            MsgrTestProbe.reset()
            model.dismiss()
            chatList.stop()
            window.isHidden = true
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
            let rendered = rendered
            let laidOut = XCTestExpectation(description: "the banner card laid out")
            laidOut.assertForOverFulfill = false
            let watcher = SplitProbeWatcher(condition: { rendered.card != nil }, met: { laidOut.fulfill() })
            watcher.track()
            let result = await XCTWaiter().fulfillment(of: [laidOut], timeout: 10)
            XCTAssertEqual(result, .completed, "the card never laid out", file: file, line: line)
        }
    }
}
