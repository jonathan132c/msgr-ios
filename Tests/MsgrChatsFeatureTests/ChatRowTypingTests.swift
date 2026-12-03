import Foundation
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-22.4-IOS: the chat row's typing copy and VoiceOver label (ChatRowPresenter), its dot timeline as a pure
/// function of time (ChatRowTypingAnimation) and its visual values (ChatListStyle → MsgrDesign).
final class ChatRowTypingTests: XCTestCase {
    private let presenter = ChatRowPresenter(
        now: Date(timeIntervalSince1970: 1_791_385_200),
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US_POSIX")
    )

    private func entry(_ kind: ConversationKind, muted: Bool = false, blocked: Bool = false) -> ChatListEntry {
        ChatListEntry(
            id: "c",
            kind: kind,
            title: "Mara Okafor",
            unreadCount: 2,
            pinned: false,
            folderID: nil,
            lastMessageAt: nil,
            latestBody: "Call me when you're free",
            draft: nil,
            isMuted: muted,
            isBlocked: blocked
        )
    }

    private func typers(_ names: String...) -> ChatListTypers {
        ChatListTypers(firstNames: names)
    }

    // MARK: - Copy (AC1, AC3)

    func testADirectRowReadsExactlyTyping() {
        XCTAssertEqual(ChatRowPresenter.typingText(kind: .direct, typers: typers("Mara")), "typing")
    }

    func testAGroupRowReadsOneTwoThenNPeople() {
        XCTAssertEqual(ChatRowPresenter.typingText(kind: .group, typers: typers("Ines")), "Ines is typing")
        XCTAssertEqual(
            ChatRowPresenter.typingText(kind: .group, typers: typers("Ines", "Jonas")),
            "Ines and Jonas are typing"
        )
        XCTAssertEqual(
            ChatRowPresenter.typingText(kind: .group, typers: typers("Ines", "Jonas", "Ama")),
            "3 people are typing"
        )
        XCTAssertEqual(
            ChatRowPresenter.typingText(kind: .group, typers: typers("A", "B", "C", "D", "E")),
            "5 people are typing"
        )
        XCTAssertNil(ChatRowPresenter.typingText(kind: .group, typers: typers()))
    }

    // MARK: - Row (AC1, AC5, AC9)

    func testATypingRowKeepsItsTimeBadgeAndPreviewAndEndsItsLabelWithTheCopy() {
        let plain = presenter.row(for: entry(.direct))
        let typing = presenter.row(for: entry(.direct), typers: typers("Mara"))

        XCTAssertEqual(typing.typingText, "typing")
        XCTAssertEqual(typing.badgeText, plain.badgeText)
        XCTAssertEqual(typing.timeLabel, plain.timeLabel)
        XCTAssertEqual(typing.preview, plain.preview)
        XCTAssertEqual(typing.accessibilityLabel, plain.accessibilityLabel)
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: typing, avatar: .initials),
            "Mara Okafor, 2 unread, typing"
        )
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: typing, avatar: .image),
            "Mara Okafor, 2 unread, profile picture, typing",
            "the typing phrase is the trailing one"
        )
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: plain, avatar: .initials),
            "Mara Okafor, 2 unread",
            "a row nobody types in reads exactly as before"
        )
    }

    func testAGroupRowsLabelEndsWithTheGroupCopy() {
        let row = presenter.row(for: entry(.group), typers: typers("Ines", "Jonas"))
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .initials),
            "Mara Okafor, 2 unread, Ines and Jonas are typing"
        )
    }

    func testMutedBlockedAndNoteToSelfRowsNeverType() {
        XCTAssertNil(presenter.row(for: entry(.direct, muted: true), typers: typers("Mara")).typingText)
        XCTAssertNil(presenter.row(for: entry(.direct, blocked: true), typers: typers("Mara")).typingText)
        XCTAssertNil(presenter.row(for: entry(.group, muted: true), typers: typers("Ines")).typingText)
        XCTAssertNil(presenter.row(for: entry(.noteToSelf), typers: typers("Me")).typingText)
        XCTAssertNil(presenter.row(for: entry(.direct), typers: nil).typingText)
    }

    // MARK: - Animation (AC4, AC6)

    func testTheDotsPeakInOrderAt0And150And300MillisecondsApart() {
        let peak = ChatRowTypingAnimation.dotPeakFraction * ChatRowTypingAnimation.dotPeriod
        for (dot, delay) in [(1, 0.0), (2, 0.15), (3, 0.3)] {
            let atPeak = ChatRowTypingAnimation.dotPhase(dot: dot, at: delay + peak)
            XCTAssertEqual(atPeak.rise, 1, accuracy: 1e-9, "dot \(dot) is not at its highest offset")
            XCTAssertEqual(atPeak.opacity, 1, accuracy: 1e-9)
            XCTAssertEqual(ChatRowTypingAnimation.dotPhase(dot: dot, at: delay).rise, 0, accuracy: 1e-9)
        }
        // Sampled at 150 ms steps, the highest dot moves 1 → 2 → 3.
        let order = [0.0, 0.15, 0.3].map { start in
            ChatRowTypingAnimation.dots.max { lhs, rhs in
                ChatRowTypingAnimation.dotPhase(dot: lhs, at: start + peak).rise
                    < ChatRowTypingAnimation.dotPhase(dot: rhs, at: start + peak).rise
            }
        }
        XCTAssertEqual(order, [1, 2, 3])
        XCTAssertEqual(ChatRowTypingAnimation.dotStagger, 0.15)
    }

    func testTheCycleRepeatsEvery1200Milliseconds() {
        XCTAssertEqual(ChatRowTypingAnimation.dotPeriod, 1.2)
        for dot in ChatRowTypingAnimation.dots {
            for time in stride(from: 0.3, through: 1.5, by: 0.05) {
                let now = ChatRowTypingAnimation.dotPhase(dot: dot, at: time)
                let later = ChatRowTypingAnimation.dotPhase(dot: dot, at: time + 1.2)
                XCTAssertEqual(now.rise, later.rise, accuracy: 1e-9, "dot \(dot) at \(time) s")
                XCTAssertEqual(now.opacity, later.opacity, accuracy: 1e-9, "dot \(dot) at \(time) s")
            }
        }
    }

    func testOpacitySpansHalfToFullAndReduceMotionHoldsTheDotsStillAtNinetyPercent() {
        let samples = stride(from: 0.0, to: 1.2, by: 0.01).map { ChatRowTypingAnimation.dotPhase(dot: 1, at: $0) }
        XCTAssertEqual(samples.map(\.opacity).min() ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(samples.map(\.opacity).max() ?? 0, 1, accuracy: 1e-3)
        for dot in ChatRowTypingAnimation.dots {
            for time in [0.0, 0.36, 0.9, 2.0] {
                XCTAssertEqual(
                    ChatRowTypingAnimation.dotPose(dot: dot, elapsed: time, reduced: true),
                    ChatRowDotPhase(rise: 0, opacity: 0.9)
                )
            }
        }
        XCTAssertEqual(ChatRowTypingAnimation.swapDuration, 0.18)
    }

    // MARK: - Render

    @MainActor
    private func render(_ row: ChatRow) -> Data? {
        let view = ConversationRowView(row: row, folders: [], onOpen: {}, onAssign: { _ in })
            .frame(width: 390, height: ChatListStyle.rowHeight)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage.flatMap { image in
            image.dataProvider?.data.map { Data(referencing: $0) }
        }
    }

    /// How many bytes of two same-size renders differ by more than `rasterJitter`. SwiftUI's offscreen rasterizer is
    /// not bit-exact between a cold first render and warm later ones: a few dozen antialiased text bytes move by 1
    /// (measured on the dev host: 24 bytes, max delta 1), while a different line changes thousands of bytes by up to
    /// 255. So "draws the same" means no byte beyond that jitter, never byte equality.
    private static let rasterJitter = 2

    private func changedBytes(_ lhs: Data, _ rhs: Data) -> Int {
        guard lhs.count == rhs.count else { return max(lhs.count, rhs.count) }
        return zip(lhs, rhs).reduce(0) { count, pair in
            abs(Int(pair.0) - Int(pair.1)) > Self.rasterJitter ? count + 1 : count
        }
    }

    /// The typing line replaces the preview (a cleared row draws no dot layer: it renders as before), and under Reduce
    /// Motion the line is static, so two renders draw the same.
    @MainActor
    func testATypingRowDrawsTheTypingLineAndAClearedOneDrawsThePreviewAgain() throws {
        ChatRowTypingMotion.uiTestReducesMotion = true
        defer { ChatRowTypingMotion.uiTestReducesMotion = false }
        let plain = presenter.row(for: entry(.direct))
        let typing = presenter.row(for: entry(.direct), typers: typers("Mara"))

        let plainBytes = try XCTUnwrap(render(plain))
        let typingBytes = try XCTUnwrap(render(typing))
        let typingAgain = try XCTUnwrap(render(typing))
        let cleared = try XCTUnwrap(render(plain))

        XCTAssertGreaterThan(changedBytes(plainBytes, typingBytes), 1000, "the typing row drew the preview")
        XCTAssertEqual(changedBytes(typingBytes, typingAgain), 0, "the reduced typing line moved between renders")
        XCTAssertEqual(changedBytes(cleared, plainBytes), 0, "a cleared row does not draw as before")
    }

    // MARK: - Timeline lifetime (AC4) and drawn opacity (AC6)

    /// AC4's second clause: the line's timeline runs only while the line is on screen and motion is not reduced, so a
    /// row that leaves the screen (`onDisappear`) pauses it until it comes back.
    @MainActor
    func testTheTimelinePausesOffScreenAndUnderReduceMotion() {
        XCTAssertFalse(ChatRowTypingMotion.isTimelinePaused(reduced: false, onScreen: true))
        XCTAssertTrue(ChatRowTypingMotion.isTimelinePaused(reduced: false, onScreen: false), "an off-screen row runs")
        XCTAssertTrue(ChatRowTypingMotion.isTimelinePaused(reduced: true, onScreen: true))
        XCTAssertTrue(ChatRowTypingMotion.isTimelinePaused(reduced: true, onScreen: false))
    }

    /// The DEBUG registry the UI test's probe reads: a row's timeline is listed while it runs and gone once it stops.
    @MainActor
    func testTheTimelineRegistryTracksRunningRowsOnly() {
        let registry = ChatRowTypingTimelines.shared
        defer {
            registry.set("mara-okafor", running: false)
            registry.set("priya-lal", running: false)
        }
        ChatRowTypingMotion.timelineChanged("priya-lal", running: true)
        ChatRowTypingMotion.timelineChanged("mara-okafor", running: true)
        XCTAssertEqual(registry.running, ["mara-okafor", "priya-lal"])
        ChatRowTypingMotion.timelineChanged("mara-okafor", running: false)
        XCTAssertEqual(registry.running, ["priya-lal"], "a row that left the screen still runs its timeline")
    }

    /// AC6's 90 %: one frame of the dots, drawn, holds each dot's centre at 90 % alpha under Reduce Motion (and at the
    /// 50 % rest without it, so the measurement can tell the two apart).
    @MainActor
    func testUnderReduceMotionTheDrawnDotsAreAtNinetyPercent() throws {
        let reduced = try dotCentreAlphas(reduced: true)
        if reduced.allSatisfy({ $0 == 0 }) {
            throw XCTSkip("this host draws the SwiftUI dots blank offscreen (the GPU-less hosted macOS VM)")
        }
        for alpha in reduced {
            XCTAssertEqual(alpha, 0.9, accuracy: 0.02, "a reduced dot is not drawn at 90 %")
        }
        for alpha in try dotCentreAlphas(reduced: false) {
            XCTAssertEqual(alpha, 0.5, accuracy: 0.02, "a resting animated dot is not drawn at 50 %")
        }
    }

    /// The alpha at each dot's centre in a 2x render of `ChatRowTypingDots` at time 0.
    @MainActor
    private func dotCentreAlphas(reduced: Bool) throws -> [Double] {
        let renderer = ImageRenderer(content: ChatRowTypingDots(elapsed: 0, reduced: reduced))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "the dots did not draw")
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        let size = Double(ChatListStyle.typingDotSize)
        let gap = Double(ChatListStyle.typingDotGap)
        return ChatRowTypingAnimation.dots.map { dot in
            let x = Int(((size + gap) * Double(dot - 1) + size / 2) * 2)
            let y = height / 2
            return Double(pixels[(y * width + x) * 4 + 3]) / 255
        }
    }

    // MARK: - Style

    func testTheTypingVisualsMapToTheDesignTokens() {
        XCTAssertEqual(ChatListStyle.typingText, MsgrColor.accent)
        XCTAssertEqual(ChatListStyle.typingDot, MsgrColor.accentFade)
        // The accent resolves to the design's dark #F2F4F1 (the monochrome accent, MSGR-27.13-IOS).
        let accent = ChatListStyle.typingText.resolve(in: MsgrAppearance.environment(.dark))
        XCTAssertEqual(accent.red, Float(0xF2) / 255, accuracy: 0.5 / 255)
        XCTAssertEqual(accent.green, Float(0xF4) / 255, accuracy: 0.5 / 255)
        XCTAssertEqual(accent.blue, Float(0xF1) / 255, accuracy: 0.5 / 255)
        XCTAssertEqual(ChatListStyle.typingDotSize, 4)
        XCTAssertEqual(ChatListStyle.typingDotRadius, 2)
        XCTAssertEqual(ChatListStyle.typingDotGap, 3)
        XCTAssertEqual(ChatListStyle.typingDotRise, 3)
        XCTAssertEqual(ChatListStyle.typingSwapOffset, 3)
        XCTAssertEqual(ChatListStyle.bodySize, 15)
    }
}
