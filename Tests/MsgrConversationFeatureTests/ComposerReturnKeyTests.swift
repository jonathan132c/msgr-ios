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

    func testTheHintCopyIsTheArtboards() {
        XCTAssertEqual(ConversationPresenter.returnToSendHint, "Return to send")
    }
}
