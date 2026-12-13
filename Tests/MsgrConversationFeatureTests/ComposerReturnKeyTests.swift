@testable import MsgrConversationFeature
import XCTest

/// MSGR-32.3-IOS: what a hardware Return key does in the composer, the whole truth table. Where it is not enabled (the
/// compact screen, no hardware keyboard) the key always passes through, so the system inserts a newline as before.
final class ComposerReturnKeyTests: XCTestCase {
    func testReturnSendsANonEmptyComposerWhenEnabled() {
        XCTAssertEqual(ComposerReturnKey.action(shift: false, enabled: true, canSend: true), .send)
    }

    func testReturnOnAnEmptyComposerIsSwallowedSoNoBlankLineIsInserted() {
        XCTAssertEqual(ComposerReturnKey.action(shift: false, enabled: true, canSend: false), .swallow)
    }

    func testShiftReturnIsAlwaysANewline() {
        XCTAssertEqual(ComposerReturnKey.action(shift: true, enabled: true, canSend: true), .passThrough)
        XCTAssertEqual(ComposerReturnKey.action(shift: true, enabled: true, canSend: false), .passThrough)
    }

    func testDisabledAlwaysPassesThroughWhateverTheDraft() {
        for shift in [false, true] {
            for canSend in [false, true] {
                XCTAssertEqual(
                    ComposerReturnKey.action(shift: shift, enabled: false, canSend: canSend), .passThrough,
                    "shift \(shift), canSend \(canSend)"
                )
            }
        }
    }

    /// The hint shows only while a 44 pt field and the 10 pt gap stay beside it: the iPad Pro 11-inch's portrait
    /// column (about 66 pt of row) hides an 80 pt hint, the artboard's column shows it.
    @MainActor
    func testTheHintShowsOnlyWhereA44PointFieldStaysBesideIt() {
        XCTAssertEqual(ConversationStyle.composerHintMinField, 44)
        XCTAssertFalse(ComposerHardwareKeyboard.showsHint(rowWidth: 66, hintWidth: 80))
        XCTAssertFalse(ComposerHardwareKeyboard.showsHint(rowWidth: 133.9, hintWidth: 80))
        XCTAssertTrue(ComposerHardwareKeyboard.showsHint(rowWidth: 134, hintWidth: 80))
        XCTAssertTrue(ComposerHardwareKeyboard.showsHint(rowWidth: 600, hintWidth: 80))
    }

    @MainActor
    func testAnUnmeasuredRowOrHintShowsNoHint() {
        XCTAssertFalse(ComposerHardwareKeyboard.showsHint(rowWidth: 0, hintWidth: 80))
        XCTAssertFalse(ComposerHardwareKeyboard.showsHint(rowWidth: 600, hintWidth: 0))
    }

    func testTheHintCopyIsTheArtboards() {
        XCTAssertEqual(ConversationPresenter.returnToSendHint, "Return to send")
    }
}
