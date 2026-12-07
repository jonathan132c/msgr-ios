import Foundation
@testable import MsgrChatsFeature
import MsgrStorage
import XCTest

/// MSGR-31.14-IOS: a row whose newest message this account sent carries its tick — a clock while sending (a chat the
/// camera send just moved to the top), then one check, a ringed check and a filled ring — and VoiceOver reads it after
/// the name and time; an incoming newest message draws none.
final class ChatRowTickTests: XCTestCase {
    private let presenter = ChatRowPresenter(
        now: Date(timeIntervalSince1970: 1_700_000_000),
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US_POSIX")
    )

    private func entry(_ tick: ChatListTick?) -> ChatListEntry {
        ChatListEntry(
            id: "c", kind: .direct, title: "Mara Okafor", unreadCount: 0, pinned: false, folderID: nil,
            lastMessageAt: nil, latestBody: "hi", draft: nil, outgoingTick: tick
        )
    }

    func testTheRowCarriesTheEntrysTick() {
        XCTAssertEqual(presenter.row(for: entry(.sending)).tick, .sending)
        XCTAssertEqual(presenter.row(for: entry(.read)).tick, .read)
        XCTAssertNil(presenter.row(for: entry(nil)).tick)
    }

    func testEachTickHasItsGlyphAndSpokenLabel() {
        XCTAssertEqual(ChatRowPresenter.tickSymbol(.sending), "clock")
        XCTAssertEqual(ChatRowPresenter.tickSymbol(.sent), "checkmark")
        XCTAssertEqual(ChatRowPresenter.tickSymbol(.delivered), "checkmark.circle")
        XCTAssertEqual(ChatRowPresenter.tickSymbol(.read), "checkmark.circle.fill")
        XCTAssertEqual(ChatRowPresenter.tickLabel(.sending), "Sending")
        XCTAssertEqual(ChatRowPresenter.tickLabel(.delivered), "Delivered")
    }

    func testVoiceOverReadsTheSendingTickAndNothingWithoutOne() {
        let sending = presenter.row(for: entry(.sending))
        XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: sending, avatar: .initials), "Mara Okafor, Sending")
        let incoming = presenter.row(for: entry(nil))
        XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: incoming, avatar: .initials), "Mara Okafor")
    }

    /// MSGR-11.223-IOS: the row hides its tick while somebody is typing (`ConversationRowView`), so VoiceOver reads
    /// the typing text, never a tick that is not drawn.
    func testATypingRowReadsTheTypingTextAndNotTheHiddenTick() {
        let typing = presenter.row(for: entry(.sending), typers: ChatListTypers(firstNames: ["Mara"]))
        XCTAssertEqual(typing.typingText, "typing")
        XCTAssertEqual(typing.tick, .sending)
        let label = ChatRowPresenter.rowAccessibilityLabel(for: typing, avatar: .initials)
        XCTAssertEqual(label, "Mara Okafor, typing")
        XCTAssertFalse(label.contains(ChatRowPresenter.tickLabel(.sending)))
        let idle = presenter.row(for: entry(.sending))
        XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: idle, avatar: .initials), "Mara Okafor, Sending")
    }

    func testTheReadTickIsTheAccentAndTheOthersAreMuted() {
        XCTAssertEqual(ChatListStyle.readTick, ChatListStyle.accent)
        XCTAssertEqual(ChatListStyle.tick, ChatListStyle.time)
    }
}
