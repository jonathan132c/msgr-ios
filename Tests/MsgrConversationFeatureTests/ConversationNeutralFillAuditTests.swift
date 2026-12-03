@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.12-IOS (Conversation): the source audit's dispositions for this module. Every secondary control or tappable
/// card formerly filled with `surface` / `surface2` takes the shared neutral fade; the composer field, the request
/// panel itself, the quote blocks and the reaction pills keep their flat fills. MSGR-27.13-IOS moved the received
/// bubble off the neutral fade onto its own `recvFade`.
final class ConversationNeutralFillAuditTests: XCTestCase {
    func testTheReceivedBubbleIsTheRecvFadeNotTheNeutralFade() {
        XCTAssertEqual(ConversationStyle.incomingFill, MsgrColor.recvFade)
        XCTAssertNotEqual(ConversationStyle.incomingFill, MsgrColor.neutralFade)
        XCTAssertEqual(ConversationStyle.outgoingFill, MsgrColor.accentFade)
    }

    /// The pinned-message bar, the request panel's buttons, the contact profile's call shortcuts, Group info's actions
    /// and Add members' secondary button fade while enabled and keep their former flat token while disabled.
    func testSecondaryControlsAndCardsAreTheNeutralFadeAndStayFlatWhileDisabled() {
        for (role, fill, flat) in [
            ("pinned bar", ConversationStyle.pinnedFill, MsgrColor.surface),
            ("request button", ConversationStyle.requestButtonFill, MsgrColor.surface),
            ("call shortcut", ContactProfileStyle.actionFill, MsgrColor.surface),
            ("group action", GroupInfoStyle.actionFill, MsgrColor.surface),
            ("Add members secondary", AddMembersStyle.secondaryFill, MsgrColor.surface2),
        ] {
            XCTAssertEqual(fill.fill(isEnabled: true), .fade(MsgrColor.neutralFade), role)
            XCTAssertEqual(fill.fill(isEnabled: false), .flat(flat), role)
        }
    }

    func testFieldsPanelsQuotesAndReactionPillsStayFlat() {
        XCTAssertEqual(ConversationStyle.fieldFill, MsgrColor.surface)
        XCTAssertEqual(ConversationStyle.requestFill, MsgrColor.surface2)
        XCTAssertEqual(ConversationStyle.quoteOnSurfaceFill, MsgrColor.surface)
        XCTAssertEqual(ConversationStyle.reactionFill, MsgrColor.surface2)
        XCTAssertEqual(ContactProfileStyle.cardFill, MsgrColor.surface)
    }
}
