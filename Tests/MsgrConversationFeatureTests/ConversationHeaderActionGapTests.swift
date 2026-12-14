#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrConversationFeature
    import MsgrDesign
    import MsgrStorage
    import SwiftUI
    import XCTest

    /// MSGR-27.21-IOS: the gap between the header's adjacent top-right action buttons (Disappearing messages, Video
    /// call, Voice call, More) is one third of the base 8 pt header gap, rounded: 3 pt. The test MEASURES the gaps in a
    /// hosted header, so it reads layout, not the token. The tap targets (44 pt), the glyphs (22 pt) and the gaps
    /// around the profile block (8 pt) must not move: the ticket changes only the inter-icon spacing.
    @MainActor
    final class ConversationHeaderActionGapTests: XCTestCase {
        private static let width: CGFloat = 390
        private static let actions = [
            "conversation-timer-button", "conversation-video-call", "conversation-voice-call", "conversation-more",
        ]
        private var window: NSWindow?

        private let presenter = ConversationPresenter(
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_GB")
        )

        override func setUp() async throws {
            MsgrTestProbe.reset()
            MsgrTestProbe.isRecording = true
        }

        override func tearDown() async throws {
            MsgrTestProbe.isRecording = false
            MsgrTestProbe.onChange = nil
            MsgrTestProbe.reset()
            window?.close()
            window = nil
        }

        private var snapshot: ConversationSnapshot {
            ConversationSnapshot(
                id: "mara-okafor",
                title: "Mara Okafor",
                isVerified: false,
                timerSeconds: nil,
                typingSince: nil,
                messages: [],
                isGroup: false,
                peerAvatar: nil
            )
        }

        private func host(_ view: some View, size: CGSize) {
            let root = view.frame(width: size.width, height: size.height)
            let hosting = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            self.window = window
        }

        private func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
            let expectation = expectation(description: description)
            let waiter = ProbeWaiter(condition: condition, expectation: expectation)
            MsgrTestProbe.onChange = { waiter.check() }
            waiter.check()
            await fulfillment(of: [expectation], timeout: 10)
            MsgrTestProbe.onChange = nil
        }

        /// Hosts the header and waits until every id in `ids` (and the profile block, and Back) has a frame.
        private func hostHeader(onBlock: (() -> Void)?, ids: [String]) async {
            let header = ConversationHeader(
                content: presenter.header(for: snapshot), onBack: {}, onBlock: onBlock, onVoiceCall: {},
                onVideoCall: {}
            )
            host(header, size: CGSize(width: Self.width, height: ConversationStyle.headerHeight))
            let needed = ["conversation-back", "conversation-profile-block"] + ids + ids.map { "\($0)-glyph" }
            await waitForProbe("the header's frames are measured") {
                needed.allSatisfy { MsgrTestProbe.frames[$0] != nil }
            }
        }

        private func frame(_ id: String) throws -> CGRect {
            try XCTUnwrap(MsgrTestProbe.frames[id], id)
        }

        private func assertGaps(between ids: [String], file: StaticString = #filePath, line: UInt = #line) throws {
            // One third of the base gap, rounded: spelled as the literal the ticket states, and as its derivation.
            let expected: CGFloat = 3
            XCTAssertEqual((8.0 / 3).rounded(), expected, file: file, line: line)
            for (previous, next) in zip(ids, ids.dropFirst()) {
                let gap = try frame(next).minX - frame(previous).maxX
                XCTAssertEqual(gap, expected, accuracy: 0.5, "\(previous) -> \(next)", file: file, line: line)
            }
        }

        func testAdjacentActionButtonsAreThreePointsApartAndNothingElseMoved() async throws {
            await hostHeader(onBlock: {}, ids: Self.actions)

            try assertGaps(between: Self.actions)
            for id in Self.actions {
                let button = try frame(id)
                XCTAssertEqual(button.width, 44, accuracy: 0.5, "\(id) tap target")
                XCTAssertEqual(button.height, 44, accuracy: 0.5, "\(id) tap target")
                let glyph = try frame("\(id)-glyph")
                XCTAssertEqual(glyph.width, 22, accuracy: 0.5, "\(id) glyph")
                XCTAssertEqual(glyph.height, 22, accuracy: 0.5, "\(id) glyph")
            }
            let midYs = try Self.actions.map { try frame($0).midY }
            for midY in midYs {
                XCTAssertEqual(midY, midYs[0], accuracy: 0.5, "the four buttons share one centre line")
            }

            let back = try frame("conversation-back")
            let profile = try frame("conversation-profile-block")
            let timer = try frame("conversation-timer-button")
            XCTAssertEqual(profile.minX - back.maxX, 8, accuracy: 0.5, "Back -> profile block is unchanged")
            XCTAssertEqual(timer.minX - profile.maxX, 8, accuracy: 0.5, "profile block -> action group is unchanged")
        }

        func testWithoutTheMoreMenuTheThreeRemainingGapsAreStillThreePoints() async throws {
            let ids = Array(Self.actions.dropLast())
            await hostHeader(onBlock: nil, ids: ids)

            XCTAssertNil(MsgrTestProbe.frames["conversation-more"], "no More menu without Block or a background")
            try assertGaps(between: ids)
            XCTAssertEqual(
                try frame("conversation-voice-call").maxX, Self.width - ConversationStyle.headerInset, accuracy: 0.5,
                "the group still ends at the header's trailing inset"
            )
        }
    }
#endif
