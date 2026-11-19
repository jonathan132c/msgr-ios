import AppKit
import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import XCTest

/// A real notices hierarchy, store observation and encrypted database. Only wall time and sleeping are controlled;
/// no test reconstructs the live/fading branches or supplies an animation origin to the indicator.
@MainActor
final class TypingIndicatorContinuityTestHost {
    let directory: URL
    let messages: MessageStore
    let model: ConversationModel
    let clock: TestNow
    let sleeper = ManualSleeper()
    let signals: TypingContinuitySignals
    private let window: NSWindow

    init() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let date = ConversationFixture.artboardNow(calendar: calendar).addingTimeInterval(3600)
        clock = TestNow(date)
        signals = TypingContinuitySignals(date: date)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TypingContinuity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: calendar
        )
        let messages = messages
        let clock = clock
        model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: NoopConversationMessaging(),
            now: { clock.now },
            calendar: calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        model.motion.now = { clock.now }
        let signals = signals
        TypingIndicatorClock.now = { signals.date }
        _ = NSApplication.shared
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let notices = TypingContinuityNotices(model: model, signals: signals)
            .environment(\.typingIndicatorFrameObserver) { id, frames in
                signals.updateFrames(frames, id: id)
            }
        window.contentView = NSHostingView(rootView: notices)
        window.orderFrontRegardless()
        flushLayout()
    }

    /// Keep the stored timestamp's Date round trip at or before the model clock. Even flooring the epoch Double
    /// can round forward when converted back to Date, making the model reject a fresh typing event as future-dated.
    var nowMilliseconds: Int64 {
        let now = clock.now
        let milliseconds = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        let storedDate = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return storedDate <= now ? milliseconds : milliseconds - 1
    }

    /// Mirror the model's timestamp conversion when waiting for a refresh timer, including the stored timestamp's
    /// millisecond precision relative to the animation clock.
    var refreshedExpiryDuration: Duration {
        let since = Date(timeIntervalSince1970: Double(nowMilliseconds) / 1000)
        let remaining = 15 - clock.now.timeIntervalSince(since)
        return .milliseconds(Int64((remaining * 1000).rounded(.up)))
    }

    func typing(_ started: Bool) throws {
        try messages.apply(
            .typing(started: started),
            guid: UUID().uuidString,
            sourceAci: ConversationFixture.peerAci,
            sourceDeviceId: 1,
            receivedAt: nowMilliseconds
        )
    }

    func receive() throws {
        try messages.apply(
            .text(timestamp: nowMilliseconds, body: "After typing", quote: nil),
            guid: UUID().uuidString,
            sourceAci: ConversationFixture.peerAci,
            sourceDeviceId: 1,
            receivedAt: nowMilliseconds
        )
    }

    func advance(seconds: TimeInterval) {
        clock.advance(seconds: seconds)
        signals.date = clock.now
        flushLayout()
    }

    func flushLayout() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.contentView?.display()
    }

    func close() {
        model.stop()
        window.close()
        sleeper.cancelAll()
        TypingIndicatorClock.now = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// Controller-readable evidence, generated only by an executed test. Dates and phases, never message content.
    func trace(_ name: String, frames: [TypingIndicatorFrame], heights: [CGFloat] = []) throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let output = root.appendingPathComponent(".build/msgr-11-152", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let records: [[String: Any]] = frames.map { frame in
            [
                "origin": frame.origin.timeIntervalSince1970,
                "date": frame.date.timeIntervalSince1970,
                "fadeStart": frame.fadeStart.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
                "shimmerOffset": frame.shimmerOffset.map { $0 as Any } ?? NSNull(),
                "dots": frame.dots.map { ["rise": $0.rise, "opacity": $0.opacity] },
                "opacity": frame.fade.opacity,
                "offsetY": Double(frame.fade.offsetY),
                "timelinePaused": frame.timelinePaused,
                "rowHeight": Double(frame.size.height),
            ]
        }
        let data = try JSONSerialization.data(
            withJSONObject: ["frames": records, "noticeHeights": heights.map { Double($0) }],
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: output.appendingPathComponent(name + ".json"), options: .atomic)
    }
}

@MainActor
@Observable
final class TypingContinuitySignals {
    var date: Date
    private var mountedFrames: [UUID: [TypingIndicatorFrame]] = [:]
    var noticeMeasurement: TypingNoticeMeasurement?

    var frames: [TypingIndicatorFrame] {
        mountedFrames.values.flatMap(\.self)
    }

    func updateFrames(_ frames: [TypingIndicatorFrame], id: UUID) {
        if frames.isEmpty {
            mountedFrames.removeValue(forKey: id)
        } else {
            mountedFrames[id] = frames
        }
    }

    var noticeSize: CGSize {
        noticeMeasurement?.size ?? .zero
    }

    /// Await an occupied outer layout for the same timestamp and live/fading state as the indicator's measurement.
    /// Empty and live layouts can share both a timestamp and a nil fade start, so presence must match too.
    var framesInMeasuredLayout: [TypingIndicatorFrame] {
        guard let noticeMeasurement, noticeMeasurement.hasTyping else { return [] }
        return frames.filter {
            $0.date == noticeMeasurement.date && $0.fadeStart == noticeMeasurement.fadeStart
                && $0.size.width > 0 && $0.size.height > 0
        }
    }

    init(date: Date) {
        self.date = date
    }
}

/// The two 1 pt markers let a measured empty hierarchy have a nonzero, independently asserted height. The actual
/// notices supply their own row and gap; the host does not duplicate that layout or draw the received message.
private struct TypingContinuityNotices: View {
    let model: ConversationModel
    let signals: TypingContinuitySignals

    var body: some View {
        let date = signals.date
        let fadeStart = model.typingFade?.start
        let hasTyping = ConversationListSlot.typing.isPresent(in: model)
        VStack(spacing: 0) {
            Color.clear.frame(height: 1)
            ConversationListNotices(model: model)
            Color.clear.frame(height: 1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: TypingNoticeSizeKey.self,
                    value: TypingNoticeMeasurement(
                        date: date,
                        fadeStart: fadeStart,
                        hasTyping: hasTyping,
                        size: geometry.size
                    )
                )
            }
        }
        .onPreferenceChange(TypingNoticeSizeKey.self) { measurement in
            Task { @MainActor in signals.noticeMeasurement = measurement }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct TypingNoticeMeasurement: Equatable, Sendable {
    let date: Date
    let fadeStart: Date?
    let hasTyping: Bool
    let size: CGSize
}

private enum TypingNoticeSizeKey: PreferenceKey {
    static let defaultValue: TypingNoticeMeasurement? = nil

    static func reduce(value: inout TypingNoticeMeasurement?, nextValue: () -> TypingNoticeMeasurement?) {
        // Unmeasured siblings contribute nil; they must not erase the background's completed layout measurement.
        value = nextValue() ?? value
    }
}
