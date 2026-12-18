import AppKit
import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import XCTest

/// The banner card's rendered frames, observable so a wait follows the card appearing.
@MainActor @Observable
private final class DotBannerFrames {
    private(set) var frames: [String: CGRect] = [:]

    func record(_ latest: [String: CGRect]) {
        frames = latest
    }

    var card: CGRect? {
        frames["card"].flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// MSGR-11.277-IOS: the in-app banner's avatar draws the sender's stored "allows screenshots" flag (it was a literal
/// false), and names it in the Open button's one label. The hosted tests run the PRODUCTION lookup
/// (`MessageStore.inAppBannerMessage`) over a real encrypted temp database seeded with a flagged Mara, through the real
/// `InAppBannerModel` and `InAppBannerOverlay`.
@MainActor
final class InAppBannerScreenshotDotTests: XCTestCase {
    private static let dotID = "in-app-banner-screenshot-dot"
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var rig: Rig?

    override func setUp() async throws {
        InAppBannerMotion.uiTestReducesMotion = true
        MsgrTestProbe.isRecording = true
        MsgrTestProbe.reset()
    }

    override func tearDown() async throws {
        InAppBannerMotion.uiTestReducesMotion = false
        rig?.tearDown()
        rig = nil
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
    }

    // MARK: Presenter

    private func message(group: Bool, flagged: Bool, reaction: Bool = false) -> InAppBannerMessage {
        InAppBannerMessage(
            messageID: "m", conversationID: "c", title: "Mara Okafor", preview: "Call me",
            isGroup: group, isReaction: reaction, screenshotsAllowed: flagged
        )
    }

    private func presentation(group: Bool, flagged: Bool, reaction: Bool = false) -> InAppBannerPresentation {
        InAppBannerPresenter.presentation(
            message(group: group, flagged: flagged, reaction: reaction), count: 1, previewsOn: true
        )
    }

    func testThePresentationCarriesTheFlagForADirectSenderAndForcesItOffForAGroup() {
        XCTAssertTrue(presentation(group: false, flagged: true).screenshotsAllowed)
        XCTAssertTrue(presentation(group: false, flagged: true, reaction: true).screenshotsAllowed)
        XCTAssertFalse(presentation(group: true, flagged: true).screenshotsAllowed, "a group never carries the dot")
        XCTAssertFalse(presentation(group: false, flagged: false).screenshotsAllowed)
    }

    func testOnlyAFlaggedOpenLabelGainsThePhraseAndTheAnnouncementIsUnchanged() {
        let flagged = presentation(group: false, flagged: true)
        let plain = presentation(group: false, flagged: false)
        XCTAssertEqual(flagged.openLabel, "Open Mara Okafor, Allows screenshots")
        XCTAssertEqual(plain.openLabel, "Open Mara Okafor")
        XCTAssertEqual(flagged.announcement, plain.announcement)
        XCTAssertEqual(flagged.body, plain.body)
    }

    // MARK: Hosted banner

    func testAFlaggedDirectSendersBannerDrawsTheDotAtTheAvatarsTopLeft() async throws {
        let rig = try makeRig()
        await rig.show(ConversationFixture.callMeID)
        await waitForSplit("the dot is measured") { MsgrTestProbe.frames[Self.dotID] != nil }
        let dot = try XCTUnwrap(MsgrTestProbe.frames[Self.dotID])
        let avatar = try XCTUnwrap(rig.frames.frames["avatar"], "the avatar was not measured")
        XCTAssertEqual(dot.minX, avatar.minX, accuracy: 0.5, "not at the avatar's left edge")
        XCTAssertEqual(dot.minY, avatar.minY, accuracy: 0.5, "not at the avatar's top edge")
        XCTAssertEqual(dot.width, avatar.width / 4, accuracy: 0.5, "25 % of the avatar")
    }

    func testAGroupConversationsBannerDrawsNoDot() async throws {
        let rig = try makeRig()
        let message = try rig.insertGroupMessage()
        await rig.show(message)
        XCTAssertNotNil(rig.frames.frames["avatar"], "the banner's avatar was drawn")
        XCTAssertNil(MsgrTestProbe.frames[Self.dotID], "a group's banner drew the dot")
    }

    func testTheBannerStaysOneButtonThatNamesTheFlagWithNoSeparateDotElement() async throws {
        let rig = try makeRig()
        await rig.show(ConversationFixture.callMeID)
        await waitForSplit("the dot is measured") { MsgrTestProbe.frames[Self.dotID] != nil }
        let open = await rig.waitForElement("in-app-banner-open") { Self.label(of: $0).contains("Allows screenshots") }
        XCTAssertTrue(open, "the Open button's label never named the flag: \(rig.dump())")
        XCTAssertFalse(
            rig.nodes().contains { Self.label(of: $0) == MsgrScreenshotWarningDot.label },
            "the dot is a separate accessibility element: \(rig.dump())"
        )
    }

    private static func label(of node: AnyObject) -> String {
        node.accessibilityLabel?() ?? ""
    }

    private func makeRig() throws -> Rig {
        let rig = try Rig()
        self.rig = rig
        return rig
    }

    /// The overlay hosted compact in an AppKit window, the real banner model on a hand clock, and their files.
    @MainActor
    private final class Rig {
        let model: InAppBannerModel
        let frames = DotBannerFrames()
        private let messages: MessageStore
        private let database: MsgrDatabase
        private let clock = InAppBannerTestClock()
        private let directory: URL
        private let window: NSWindow
        private let host: NSHostingView<AnyView>

        init() throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("InAppBannerScreenshotDot-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            let database = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
            )
            self.database = database
            let messages = MessageStore(database: database)
            self.messages = messages
            try ConversationFixture.seed(
                conversations: ConversationStore(database: database), messages: messages,
                calendar: InAppBannerScreenshotDotTests.calendar
            )
            try ConversationFixture.seedFlaggedPeer(database: database)
            let model = InAppBannerModel(clock: clock.clock)
            model.updateContext(InAppBannerContext(active: true, tabsVisible: true, requiresAuthentication: false))
            self.model = model
            let frames = frames
            let root = InAppBannerOverlay(model: model, onLayout: { frames.record($0) })
                .environment(\.horizontalSizeClass, .compact)
                .frame(width: 390, height: 844, alignment: .topLeading)
            // SwiftUI builds its accessibility tree only once an assistive client has asked for it.
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: true as NSNumber,
                with: "AXEnhancedUserInterface"
            )
            host = NSHostingView(rootView: AnyView(root))
            window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 390, height: 844), styleMask: [.borderless],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
        }

        func tearDown() {
            model.dismiss()
            window.close()
            try? FileManager.default.removeItem(at: directory)
        }

        /// A committed incoming message in a group whose roster holds the flagged Mara.
        func insertGroupMessage() throws -> String {
            let group = GroupRecord(
                id: UUID().uuidString, key: Data(count: 32), revision: 1, name: "Tenants Union",
                members: [
                    GroupMember(aci: ConversationFixture.selfAci, role: .member),
                    GroupMember(aci: ConversationFixture.peerAci, role: .admin),
                ]
            )
            let conversation = try GroupStore(database: database).save(group)
            let id = UUID().uuidString.lowercased()
            try ConversationStore(database: database).insertMessage(NewMessage(
                id: id, conversationID: conversation, timestamp: 1, body: "Hello all",
                senderAci: ConversationFixture.peerAci
            ))
            return id
        }

        /// Shows the banner for `messageID` through the PRODUCTION lookup and waits, bounded, for the card to lay out.
        func show(_ messageID: String, file: StaticString = #filePath, line: UInt = #line) async {
            let messages = messages
            let local = ConversationFixture.selfAci
            let model = model
            model.receive(
                messageID: messageID,
                lookup: {
                    await Task.detached {
                        let found = try? messages.inAppBannerMessage(
                            messageID: messageID, localAci: local, previewsOn: true
                        )
                        return (found, true)
                    }.value
                },
                revalidate: { model.context }
            )
            await model.settled()
            let frames = frames
            let laidOut = XCTestExpectation(description: "the banner card laid out")
            laidOut.assertForOverFulfill = false
            let watcher = SplitWaiter(
                condition: { frames.card != nil && frames.frames["avatar"] != nil }, expectation: laidOut
            )
            watcher.arm()
            let result = await XCTWaiter().fulfillment(of: [laidOut], timeout: 10)
            XCTAssertEqual(result, .completed, "the card never laid out", file: file, line: line)
        }

        func nodes() -> [AnyObject] {
            var queue: [AnyObject] = [host]
            var seen = Set<ObjectIdentifier>()
            var all: [AnyObject] = []
            while !queue.isEmpty {
                let node = queue.removeFirst()
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                all.append(node)
                queue += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            }
            return all
        }

        func dump() -> String {
            nodes().map { "\($0.accessibilityIdentifier?() ?? "-"): \($0.accessibilityLabel?() ?? "")" }
                .joined(separator: " | ")
        }

        /// Waits (at most 3 s) for the `identifier` element to satisfy `condition`; the tree publishes no change
        /// signal, so the condition itself is the signal.
        func waitForElement(_ identifier: String, where condition: (AnyObject) -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                if let node = nodes().first(where: { $0.accessibilityIdentifier?() == identifier }), condition(node) {
                    return true
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }
    }
}
