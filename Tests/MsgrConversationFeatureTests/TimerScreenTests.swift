import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-5.3-IOS: the Timer screen's deterministic leg — the nine rows in the artboard's order and labels, the
/// selected row's state, the footnotes verbatim, the custom-duration bounds and the style tokens the artboard names
/// (design/msgr/Timer.dc.html). The simulator leg (ConversationUITests) checks the rendered screen.
final class TimerPresenterTests: XCTestCase {
    func testNineRowsInTheArtboardsOrderWithKebabIdentifiers() {
        let rows = TimerPresenter.rows(selectedSeconds: 604_800)
        XCTAssertEqual(
            rows.map(\.label),
            ["Off", "30 seconds", "5 minutes", "1 hour", "8 hours", "1 day", "1 week", "4 weeks", "Custom time"]
        )
        XCTAssertEqual(rows.map(\.identifier), [
            "timer-option-off",
            "timer-option-30-seconds",
            "timer-option-5-minutes",
            "timer-option-1-hour",
            "timer-option-8-hours",
            "timer-option-1-day",
            "timer-option-1-week",
            "timer-option-4-weeks",
            "timer-option-custom-time",
        ])
        XCTAssertEqual(rows.filter(\.isSelected).map(\.label), ["1 week"])
        XCTAssertEqual(rows[6].accessibilityValue, "Selected")
        XCTAssertEqual(rows[0].accessibilityValue, "")
    }

    func testOffAndCustomSelection() {
        XCTAssertEqual(TimerPresenter.rows(selectedSeconds: nil).filter(\.isSelected).map(\.label), ["Off"])
        let custom = TimerPresenter.rows(selectedSeconds: 90)
        XCTAssertEqual(custom.filter(\.isSelected).map(\.label), ["Custom time"])
        XCTAssertEqual(custom.last?.accessibilityValue, "Selected, 90 seconds")
    }

    func testTheCopyIsVerbatim() {
        XCTAssertEqual(TimerPresenter.title, "Disappearing messages")
        XCTAssertEqual(TimerPresenter.backToConversation, "Back to conversation")
        XCTAssertEqual(
            TimerPresenter.explanation,
            "New messages in this chat are removed from every device after the time you pick. "
                + "Everyone in the chat sees when the timer changes."
        )
        XCTAssertEqual(TimerPresenter.footnotes.map(\.label), ["For you", "For them", "Backups"])
        XCTAssertEqual(TimerPresenter.footnotes.map(\.text), [
            "The countdown starts when you send.",
            "The countdown starts when they read it.",
            "Timers under 1 day are never backed up.",
        ])
        XCTAssertEqual(
            TimerPresenter.footnotes.map(\.identifier),
            ["timer-footnote-for-you", "timer-footnote-for-them", "timer-footnote-backups"]
        )
    }

    func testCustomDurationsAreBoundedOneSecondToFourWeeks() {
        XCTAssertEqual(
            TimerPresenter.parts(seconds: 93784),
            TimerPresenter.DurationParts(days: 1, hours: 2, minutes: 3, seconds: 4)
        )
        XCTAssertEqual(TimerPresenter.parts(seconds: 93784).totalSeconds, 93784)
        XCTAssertEqual(TimerPresenter.DurationParts(days: 0, hours: 0, minutes: 0, seconds: 0).totalSeconds, 1)
        let overLong = TimerPresenter.DurationParts(days: 28, hours: 23, minutes: 0, seconds: 0)
        XCTAssertEqual(overLong.totalSeconds, 2_419_200)
        XCTAssertEqual(TimerPresenter.dayRange, 0 ... 28)
    }
}

@MainActor
final class TimerModelTests: XCTestCase {
    /// Records saves; throws `SaveFailed` when told to.
    private final class Saves: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int] = []
        var fails = false

        var saved: [Int] {
            lock.withLock { values }
        }

        func save(_ seconds: Int) throws {
            try lock.withLock {
                values.append(seconds)
                if fails {
                    throw SaveFailed()
                }
            }
        }
    }

    func testPickingAPresetSelectsAndSavesIt() async {
        let saves = Saves()
        let model = TimerModel(selectedSeconds: nil) { try saves.save($0) }
        XCTAssertEqual(model.selectedSeconds, 0)

        await model.select(.preset(604_800))?.value

        XCTAssertEqual(saves.saved, [604_800])
        XCTAssertEqual(model.selectedSeconds, 604_800)
        XCTAssertNil(model.select(.preset(604_800)), "re-picking the selection saves nothing")
        XCTAssertEqual(saves.saved, [604_800])
    }

    func testAFailedSaveRestoresTheSelection() async {
        let saves = Saves()
        saves.fails = true
        let model = TimerModel(selectedSeconds: 30) { try saves.save($0) }

        await model.select(.preset(0))?.value

        XCTAssertEqual(model.selectedSeconds, 30)
        XCTAssertTrue(model.saveFailed)
    }

    func testCustomTimeOpensTheBoundedPickerAndSavesItsDuration() async {
        let saves = Saves()
        let model = TimerModel(selectedSeconds: 30) { try saves.save($0) }

        XCTAssertNil(model.select(.custom))
        XCTAssertTrue(model.isPickingCustom, "Custom time opens the duration picker")
        XCTAssertEqual(model.customParts, TimerPresenter.DurationParts(days: 0, hours: 0, minutes: 0, seconds: 30))
        XCTAssertTrue(saves.saved.isEmpty)

        model.customParts = TimerPresenter.DurationParts(days: 0, hours: 0, minutes: 1, seconds: 30)
        await model.confirmCustom()?.value

        XCTAssertFalse(model.isPickingCustom)
        XCTAssertEqual(saves.saved, [90])
        XCTAssertEqual(model.rows.filter(\.isSelected).map(\.label), ["Custom time"])
    }

    func testCancellingTheCustomPickerKeepsTheSelection() {
        let model = TimerModel(selectedSeconds: 3600) { _ in }
        model.select(.custom)
        model.cancelCustom()
        XCTAssertFalse(model.isPickingCustom)
        XCTAssertEqual(model.selectedSeconds, 3600)
    }
}

/// What a told-to-fail `TimerModelTests.Saves` throws.
private struct SaveFailed: Error {}

final class TimerStyleTests: XCTestCase {
    private func assertColor(_ color: Color, _ hex: UInt32, _ role: String, line: UInt = #line) {
        let resolved = color.resolve(in: EnvironmentValues())
        let expected = [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF].map { Float($0) / 255 }
        for (want, got) in zip(expected, [resolved.red, resolved.green, resolved.blue]) {
            XCTAssertEqual(got, want, accuracy: 0.5 / 255, role, line: line)
        }
        XCTAssertEqual(resolved.opacity, 1, accuracy: 0.001, role, line: line)
    }

    func testTheSelectedRowHasTheAccentRingAndDotOnItsFill() {
        assertColor(TimerStyle.ring(isSelected: true), 0xC8F169, "selected ring (MsgrColor.accent)")
        assertColor(TimerStyle.dot(isSelected: true), 0xC8F169, "selected dot")
        assertColor(TimerStyle.rowFill(isSelected: true), 0x1F2A14, "selected fill")
        XCTAssertEqual(TimerStyle.ring(isSelected: true), MsgrColor.accent)
    }

    func testOtherRowsHaveTheInactiveRingAndNoFill() {
        assertColor(TimerStyle.ring(isSelected: false), 0x4A565B, "inactive ring")
        XCTAssertEqual(TimerStyle.rowFill(isSelected: false).resolve(in: EnvironmentValues()).opacity, 0)
        XCTAssertEqual(TimerStyle.dot(isSelected: false).resolve(in: EnvironmentValues()).opacity, 0)
    }

    func testTheArtboardsMetrics() {
        XCTAssertEqual(TimerStyle.rowHeight, 50)
        XCTAssertGreaterThanOrEqual(TimerStyle.rowHeight, TimerStyle.minHitTarget)
        XCTAssertEqual(TimerStyle.ringSize, 22)
        XCTAssertEqual(TimerStyle.ringWidth, 2)
        XCTAssertEqual(TimerStyle.listCornerRadius, 20)
        XCTAssertEqual(TimerStyle.footnoteLabelWidth, 64)
        assertColor(TimerStyle.listFill, 0x171C1F, "list fill")
        assertColor(TimerStyle.rowDivider, 0x0F1315, "row divider")
        assertColor(TimerStyle.footnoteBorder, 0x2A3338, "footnote border")
        assertColor(TimerStyle.footnoteLabel, 0xC8F169, "footnote label")
        assertColor(TimerStyle.footnoteText, 0x9BA7A6, "footnote text")
    }
}
