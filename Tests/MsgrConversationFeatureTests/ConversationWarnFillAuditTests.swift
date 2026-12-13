@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.8-IOS AC4 (conversation module): the source audit's dispositions. Leave group and Block are destructive
/// text on a SOFT warn surface (never a solid fill), so they keep the flat `warn` on the warn family's `warnSoft`; the
/// recording indicator is a semantic warning indicator and stays solid `warn`, as does every destructive or failure
/// text.
final class ConversationWarnFillAuditTests: XCTestCase {
    func testSoftDestructiveButtonsUseWarnSoftUnderTheFlatWarn() {
        XCTAssertEqual(GroupInfoStyle.leaveFill, MsgrColor.warnSoft)
        XCTAssertEqual(GroupInfoStyle.leaveForeground, MsgrColor.warn)
        XCTAssertEqual(ContactProfileStyle.blockFill, MsgrColor.warnSoft)
        XCTAssertEqual(ContactProfileStyle.blockForeground, MsgrColor.warn)
    }

    /// MSGR-11.258-IOS: the iPad inspector's Leave group is the same soft destructive button as the pushed screen's.
    func testTheInspectorsLeaveGroupMatchesThePushedScreen() {
        XCTAssertEqual(ConversationInspectorStyle.leaveFill, GroupInfoStyle.leaveFill)
        XCTAssertEqual(ConversationInspectorStyle.leaveFill, MsgrColor.warnSoft)
        XCTAssertEqual(ConversationInspectorStyle.leaveInk, GroupInfoStyle.leaveForeground)
    }

    func testIndicatorsAndDestructiveTextStayTheFlatWarn() {
        let flat: [(String, Color)] = [
            ("recording indicator", ConversationStyle.recordingIndicator),
            ("send blocked", ConversationStyle.sendBlockedText),
            ("request Block / Report", ConversationStyle.requestDestructive),
            ("safety number mismatch", SafetyNumberStyle.mismatchForeground),
            ("nickname Remove", ContactProfileStyle.removeForeground),
            ("group failure", GroupInfoStyle.failure),
            ("contact failure", ContactProfileStyle.failure),
            ("timer failure", TimerStyle.failure),
            ("add members failure", AddMembersStyle.failure),
        ]
        for (name, color) in flat {
            XCTAssertEqual(color, MsgrColor.warn, name)
        }
    }
}
