import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-5.7-IOS: the presenter's Edited caption, reaction pills, pinned banner, composer mode and edit window.
final class ConversationPresenterInteractionTests: XCTestCase {
    private let presenter: ConversationPresenter = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return ConversationPresenter(calendar: calendar, locale: Locale(identifier: "en_GB"))
    }()

    private func message(
        _ id: String,
        body: String?,
        editedAt: Int64? = nil,
        direction: MessageDirection = .incoming
    ) -> ConversationMessage {
        ConversationMessage(
            id: id,
            direction: direction,
            kind: .text,
            systemType: nil,
            timestamp: 0,
            body: body,
            status: direction == .outgoing ? .read : nil,
            quote: nil,
            editedAt: editedAt
        )
    }

    func testAnEditedMessagesCaptionStartsWithEdited() {
        XCTAssertEqual(
            ConversationPresenter.statusLine(time: "14:02", status: .read, edited: true),
            "Edited · 14:02 · Read"
        )
        XCTAssertEqual(ConversationPresenter.statusLine(time: "14:02", status: .read), "14:02 · Read")
        let incoming = presenter.row(for: message("m", body: "x", editedAt: 5), peerName: "Mara")
        XCTAssertEqual(incoming.caption, "Edited · \(presenter.time(0))")
        XCTAssertTrue(incoming.isEdited)
    }

    func testAPillShowsItsCountOnlyAboveOneAndSaysWhoseItIs() {
        XCTAssertEqual(ReactionPill(emoji: "❤️", count: 1, isMine: false).text, "❤️")
        XCTAssertEqual(ReactionPill(emoji: "❤️", count: 2, isMine: true).text, "❤️ 2")
        XCTAssertEqual(
            ReactionPill(emoji: "❤️", count: 2, isMine: true).accessibilityLabel,
            "❤️, 2 reactions, including yours"
        )
    }

    func testTheBannerNamesThePinCountsAndWraps() {
        let snapshot = ConversationSnapshot(
            id: "c",
            title: "Mara",
            isVerified: false,
            timerSeconds: nil,
            typingSince: nil,
            messages: [message("a", body: "first"), message("b", body: "second")],
            pinnedMessageIDs: ["b", "a", "gone"]
        )

        XCTAssertEqual(presenter.pinnedBanner(for: snapshot, index: 0)?.text, "Pinned: second")
        XCTAssertEqual(presenter.pinnedBanner(for: snapshot, index: 0)?.counter, "1 of 3")
        XCTAssertEqual(presenter.pinnedBanner(for: snapshot, index: 2)?.text, "Pinned message", "outside the window")
        XCTAssertEqual(presenter.pinnedBanner(for: snapshot, index: 3)?.counter, "1 of 3")
        XCTAssertTrue(presenter.rows(for: snapshot)[1].isPinned)
        XCTAssertNil(presenter.pinnedBanner(for: ConversationSnapshot(
            id: "c", title: nil, isVerified: false, timerSeconds: nil, typingSince: nil, messages: []
        ), index: 0))
    }

    func testABlockOutranksARequestWhichOutranksAChangedSafetyNumber() {
        func mode(_ state: ConversationRequestState, blocked: Bool, changed: Bool) -> ComposerMode {
            ConversationPresenter.composerMode(for: ConversationSnapshot(
                id: "c",
                title: nil,
                isVerified: false,
                timerSeconds: nil,
                typingSince: nil,
                messages: [],
                safetyNumberChanged: changed,
                requestState: state,
                isBlocked: blocked
            ))
        }
        // Block leaves request_state alone, so a blocked request is pending AND blocked: it must show the blocked
        // line (with Unblock), never the Accept / Block / Report panel again.
        XCTAssertEqual(mode(.pending, blocked: true, changed: true), .blocked)
        XCTAssertEqual(mode(.pending, blocked: true, changed: false), .blocked)
        XCTAssertEqual(mode(.pending, blocked: false, changed: true), .messageRequest)
        XCTAssertEqual(mode(.accepted, blocked: true, changed: true), .blocked)
        XCTAssertEqual(mode(.accepted, blocked: false, changed: true), .safetyNumberChanged)
        XCTAssertEqual(mode(.accepted, blocked: false, changed: false), .compose)
    }

    func testTheEditWindowIsTwentyFourHoursForOwnMessagesOnly() {
        let own = presenter.row(for: message("m", body: "x", direction: .outgoing), peerName: "Mara")
        let theirs = presenter.row(for: message("n", body: "y"), peerName: "Mara")
        let day = TimeInterval(MessageStore.editWindow) / 1000

        XCTAssertTrue(ConversationPresenter.isEditable(own, now: Date(timeIntervalSince1970: day)))
        XCTAssertFalse(ConversationPresenter.isEditable(own, now: Date(timeIntervalSince1970: day + 1)))
        XCTAssertFalse(ConversationPresenter.isEditable(theirs, now: Date(timeIntervalSince1970: 1)))
    }

    func testADroppedContentRowSaysTheEditWasIgnored() {
        let row = presenter.row(
            for: ConversationMessage(
                id: "d",
                direction: .incoming,
                kind: .system,
                systemType: .droppedContent,
                timestamp: 0,
                body: nil,
                status: nil,
                quote: nil
            ),
            peerName: "Mara"
        )
        XCTAssertEqual(row.text, "A message edit was ignored")
    }

    /// MSGR-11.32-IOS: the request notice and the interaction failure line are announced to VoiceOver when they
    /// appear (or the notice changes), never when they clear or stay the same.
    func testTheNoticesAreAnnouncedWhenTheyAppearAndNeverWhenTheyClear() {
        let failed = ConversationPresenter.requestActionFailedText
        let reported = ConversationPresenter.reportedText
        XCTAssertEqual(ConversationPresenter.requestNoticeAnnouncement(previous: nil, current: failed), failed)
        XCTAssertEqual(ConversationPresenter.requestNoticeAnnouncement(previous: failed, current: reported), reported)
        XCTAssertNil(ConversationPresenter.requestNoticeAnnouncement(previous: reported, current: nil))
        XCTAssertNil(ConversationPresenter.requestNoticeAnnouncement(previous: failed, current: failed))
        XCTAssertNil(ConversationPresenter.requestNoticeAnnouncement(previous: nil, current: nil))

        XCTAssertEqual(ConversationPresenter.interactionFailedText, "That could not be done. Try again.")
        XCTAssertEqual(
            ConversationPresenter.interactionFailedAnnouncement(previous: false, current: true),
            "That could not be done. Try again."
        )
        XCTAssertNil(ConversationPresenter.interactionFailedAnnouncement(previous: true, current: false))
        XCTAssertNil(ConversationPresenter.interactionFailedAnnouncement(previous: true, current: true))
        XCTAssertNil(ConversationPresenter.interactionFailedAnnouncement(previous: false, current: false))
    }
}
