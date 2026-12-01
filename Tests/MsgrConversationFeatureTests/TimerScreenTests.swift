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

    /// MSGR-11.25-IOS: the wheel rows read "1 day" / "2 days", never "1 days"; the identifiers stay fixed.
    func testWheelLabelsAreSingularOnlyForOne() {
        let expected: [TimerPresenter.DurationUnit: [String]] = [
            .days: ["1 day", "2 days", "timer-custom-days"],
            .hours: ["1 hour", "2 hours", "timer-custom-hours"],
            .minutes: ["1 minute", "2 minutes", "timer-custom-minutes"],
            .seconds: ["1 second", "2 seconds", "timer-custom-seconds"],
        ]
        XCTAssertEqual(Set(expected.keys), Set(TimerPresenter.DurationUnit.allCases))
        for (unit, strings) in expected {
            XCTAssertEqual(
                [TimerPresenter.wheelLabel(1, unit: unit), TimerPresenter.wheelLabel(2, unit: unit), unit.identifier],
                strings
            )
            XCTAssertEqual(TimerPresenter.wheelLabel(0, unit: unit), "0 \(unit.rawValue)")
        }
        XCTAssertEqual(TimerPresenter.DurationUnit.days.range, 0 ... 28)
        XCTAssertEqual(TimerPresenter.DurationUnit.hours.range, 0 ... 23)
        XCTAssertEqual(TimerPresenter.DurationUnit.seconds.range, 0 ... 59)
    }

    /// MSGR-11.25-IOS: the dialed total is reported unclamped, and only 1 second … 4 weeks is within bounds.
    func testDialedDurationsReportTheirBounds() {
        let zero = TimerPresenter.DurationParts(days: 0, hours: 0, minutes: 0, seconds: 0)
        XCTAssertEqual(zero.dialedSeconds, 0)
        XCTAssertFalse(zero.isWithinBounds)
        XCTAssertTrue(TimerPresenter.DurationParts(days: 0, hours: 0, minutes: 0, seconds: 1).isWithinBounds)
        XCTAssertTrue(TimerPresenter.DurationParts(days: 28, hours: 0, minutes: 0, seconds: 0).isWithinBounds)
        let overLong = TimerPresenter.DurationParts(days: 28, hours: 0, minutes: 0, seconds: 1)
        XCTAssertEqual(overLong.dialedSeconds, 2_419_201)
        XCTAssertFalse(overLong.isWithinBounds)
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

    /// MSGR-11.25-IOS: 0d 0h 0m 0s and 28d + 1 s are refused — the picker stays open and nothing is saved — instead
    /// of being clamped to 1 s / 4 weeks; the bounds themselves still save.
    func testAnOutOfBoundsCustomDurationCannotBeSet() async {
        let saves = Saves()
        let model = TimerModel(selectedSeconds: 30) { try saves.save($0) }
        model.select(.custom)

        model.customParts = TimerPresenter.DurationParts(days: 0, hours: 0, minutes: 0, seconds: 0)
        XCTAssertFalse(model.canConfirmCustom)
        XCTAssertNil(model.confirmCustom())
        model.customParts = TimerPresenter.DurationParts(days: 28, hours: 0, minutes: 0, seconds: 1)
        XCTAssertFalse(model.canConfirmCustom)
        XCTAssertNil(model.confirmCustom())

        XCTAssertTrue(model.isPickingCustom, "the picker stays open")
        XCTAssertTrue(saves.saved.isEmpty, "nothing was clamped and saved")
        XCTAssertEqual(model.selectedSeconds, 30)

        model.customParts = TimerPresenter.DurationParts(days: 28, hours: 0, minutes: 0, seconds: 0)
        XCTAssertTrue(model.canConfirmCustom)
        await model.confirmCustom()?.value
        XCTAssertEqual(saves.saved, [2_419_200])
        XCTAssertFalse(model.isPickingCustom)
    }

    /// MSGR-11.25-IOS: a change of the stored timer moves an idle screen's selection.
    func testAnExternalTimerChangeMovesTheSelection() {
        let model = TimerModel(selectedSeconds: 30) { _ in }

        model.timerChanged(604_800)
        XCTAssertEqual(model.selectedSeconds, 604_800)
        model.timerChanged(nil)
        XCTAssertEqual(model.selectedSeconds, 0, "nil is Off")
        model.timerChanged(9_999_999)
        XCTAssertEqual(model.selectedSeconds, 2_419_200, "normalized")
    }

    /// MSGR-11.25-IOS: a change arriving while a save is in flight neither overrides the pending pick nor is lost: it
    /// is applied once the save finished — after the failed save's rollback.
    func testAnExternalChangeDuringAFailingSaveIsAppliedAfterTheRollback() async {
        let (outcomes, release) = AsyncStream<Bool>.makeStream()
        let model = TimerModel(selectedSeconds: 30) { _ in
            for await succeeded in outcomes {
                if succeeded {
                    return
                }
                throw SaveFailed()
            }
        }
        let save = model.select(.preset(0))
        XCTAssertEqual(model.selectedSeconds, 0, "the pick shows at once")

        model.timerChanged(3600)
        XCTAssertEqual(model.selectedSeconds, 0, "the in-flight pick is not overridden")

        release.yield(false)
        await save?.value

        XCTAssertTrue(model.saveFailed)
        XCTAssertEqual(model.selectedSeconds, 3600, "the stored timer, not the stale pre-pick value")
    }

    func testAnExternalChangeDuringASucceedingSaveKeepsTheLatestStoredTimer() async {
        let (outcomes, release) = AsyncStream<Bool>.makeStream()
        let model = TimerModel(selectedSeconds: 30) { _ in
            for await succeeded in outcomes {
                if succeeded {
                    return
                }
                throw SaveFailed()
            }
        }
        let save = model.select(.preset(604_800))
        model.timerChanged(604_800)

        release.yield(true)
        await save?.value

        XCTAssertFalse(model.saveFailed)
        XCTAssertEqual(model.selectedSeconds, 604_800)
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
        let resolved = color.resolve(in: MsgrAppearance.environment(.dark))
        let expected = [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF].map { Float($0) / 255 }
        for (want, got) in zip(expected, [resolved.red, resolved.green, resolved.blue]) {
            XCTAssertEqual(got, want, accuracy: 0.5 / 255, role, line: line)
        }
        XCTAssertEqual(resolved.opacity, 1, accuracy: 0.001, role, line: line)
    }

    func testTheSelectedRowHasTheAccentRingAndDotOnItsFill() {
        assertColor(TimerStyle.ring(isSelected: true), 0x7DBDF8, "selected ring (MsgrColor.accent)")
        // MSGR-27.7-IOS: the selected radio's dot is the shared accent fade; the ring stays the flat accent.
        XCTAssertEqual(TimerStyle.selectedDot, MsgrColor.accentFade, "selected dot")
        XCTAssertEqual(TimerStyle.dot(isSelected: true), .fade(MsgrColor.accentFade), "selected dot selector")
        XCTAssertEqual(TimerStyle.dot(isSelected: false), .flat(MsgrColor.transparent), "unselected dot selector")
        assertColor(TimerStyle.rowFill(isSelected: true), 0x14263A, "selected fill (accentSoft)")
        XCTAssertEqual(TimerStyle.ring(isSelected: true), MsgrColor.accent)
    }

    func testOtherRowsHaveTheInactiveRingAndNoFill() {
        assertColor(TimerStyle.ring(isSelected: false), 0x4A565B, "inactive ring")
        XCTAssertEqual(TimerStyle.rowFill(isSelected: false).resolve(in: MsgrAppearance.environment(.dark)).opacity, 0)
        XCTAssertEqual(TimerStyle.unselectedDot.resolve(in: MsgrAppearance.environment(.dark)).opacity, 0)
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
        assertColor(TimerStyle.footnoteLabel, 0x7DBDF8, "footnote label")
        assertColor(TimerStyle.footnoteText, 0x9BA7A6, "footnote text")
    }

    /// `MsgrPressStyle` neither tints nor dims, so the custom picker's Set carries its own disabled colour.
    func testADisabledPickerActionIsMuted() {
        XCTAssertEqual(TimerStyle.pickerActionForeground(isEnabled: true), MsgrColor.accent)
        XCTAssertEqual(TimerStyle.pickerActionForeground(isEnabled: false), MsgrColor.muted)
    }
}
