@testable import MsgrAppShell
import XCTest

/// MSGR-32.8-IOS: "Unlink this iPad" is offered by the account mode alone — a linked iPad at any width, never a phone
/// (the iPhone Duo included). The gate takes no size-class, width or idiom input, so no layout can change its answer.
final class SettingsRowGateTests: XCTestCase {
    func testOnlyALinkedIPadOffersUnlinkThisDevice() {
        XCTAssertTrue(SettingsRowGate.showsUnlinkThisDevice(for: .pad))
        XCTAssertFalse(SettingsRowGate.showsUnlinkThisDevice(for: .phone))
    }

    /// The compact Settings and the regular-width split read the same gate: the answer is a function of the mode only,
    /// so a phone at regular width (the unfolded Duo) and a pad at compact width (Split View) keep their answers.
    func testTheAnswerIsAFunctionOfTheModeAlone() {
        let gate: (AccountMode) -> Bool = SettingsRowGate.showsUnlinkThisDevice(for:)
        XCTAssertEqual([AccountMode.pad, .phone].map(gate), [true, false])
        XCTAssertEqual(AccountMode.resolve(isPad: true), .pad)
        XCTAssertEqual(AccountMode.resolve(isPad: false), .phone)
    }
}
