import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import SwiftUI
import XCTest

/// The pure formatting: times, status lines, quote authors, the typing row and system rows.
final class ConversationPresenterTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private let presenter = ConversationPresenter(
        calendar: calendar,
        locale: Locale(identifier: "en_GB"),
        tintCount: 5
    )

    private func at(_ hour: Int, _ minute: Int) -> Int64 {
        let date = Self.calendar.date(from: DateComponents(year: 2026, month: 10, day: 7, hour: hour, minute: minute))
        return Int64((date ?? Date()).timeIntervalSince1970 * 1000)
    }

    private func message(
        _ direction: MessageDirection,
        kind: MessageKind = .text,
        system: SystemMessageType? = nil,
        body: String? = "b",
        status: MessageStatus? = nil,
        quote: QuotePreview? = nil,
        attachments: [AttachmentDescriptor] = []
    ) -> ConversationMessage {
        ConversationMessage(
            id: "m",
            direction: direction,
            kind: kind,
            systemType: system,
            timestamp: at(14, 2),
            body: body,
            status: status,
            quote: quote,
            attachments: attachments
        )
    }

    func testEmojiBodyClassificationCountsGraphemesAndIgnoresWhitespace() {
        let halfGap = String(repeating: " ", count: 2048)
        let cases: [(String, Int?)] = [
            ("👍\(halfGap)\(halfGap)👍", 2), ("👍\(halfGap)x\(halfGap.dropFirst())👍", nil),
            ("👨‍👩‍👧‍👦", 1), ("👍🏽", 1), (" \t👨‍👩‍👧‍👦\n👍🏽 ", 2), ("🇨🇦1️⃣", 2),
            ("🇪🇺🇺🇳", 2), ("🇦🇦", nil), ("👍🇦🇦", nil), ("🇿🇿", nil),
            ("👍🏽👍🏽👍🏽", nil), ("", nil), (" \n\t", nil), ("1", nil), ("👍🏽!", nil), ("a👍🏽", nil), ("👍🏽a", nil),
            ("😶\u{200D}🌫", 1), (" 😶\u{200D}🌫\t👍🏽 ", 2), ("😶\u{200D}🌫👍🏽👍🏽", nil), ("👍🏽 \u{0301}", nil),
        ]
        for (body, count) in cases {
            let row = presenter.row(for: message(.incoming, body: body), peerName: "Mara")
            XCTAssertEqual(row.enlargedEmojiCount, count, body.debugDescription)
            XCTAssertEqual(row.text, body)
        }
    }

    func testAttachmentCaptionsAndSystemRowsKeepTheirRegularPresentation() {
        let file = AttachmentDescriptor(
            position: 0, contentType: "text/plain", fileName: "Note.txt", size: 4, durationMs: nil,
            width: nil, height: nil, viewOnce: false, state: .pending, waveform: nil
        )
        let attachment = message(.outgoing, body: "👍🏽", attachments: [file])
        let system = message(.incoming, kind: .system, body: "👍🏽")
        XCTAssertNil(presenter.row(for: attachment, peerName: "Mara").enlargedEmojiCount)
        XCTAssertNil(presenter.row(for: system, peerName: "Mara").enlargedEmojiCount)
    }

    func testTheStatusLineFollowsTheStatus() {
        XCTAssertEqual(ConversationPresenter.statusLine(time: "14:02", status: nil), "14:02")
        XCTAssertEqual(ConversationPresenter.statusLine(time: "14:02", status: .sent), "14:02 · Sent")
        XCTAssertEqual(ConversationPresenter.statusLine(time: "14:02", status: .delivered), "14:02 · Delivered")
        XCTAssertEqual(ConversationPresenter.statusLine(time: "14:02", status: .read), "14:02 · Read")
    }

    func testIncomingRowsCarryTheirTimeAndOutgoingTheirStatus() {
        let incoming = presenter.row(for: message(.incoming, status: .read), peerName: "Mara Okafor")
        XCTAssertEqual(incoming.kind, .incoming)
        XCTAssertEqual(incoming.caption, "14:02", "an incoming row shows only its time")
        let outgoing = presenter.row(for: message(.outgoing, status: .read), peerName: "Mara Okafor")
        XCTAssertEqual(outgoing.kind, .outgoing)
        XCTAssertEqual(outgoing.caption, "14:02 · Read")
    }

    /// MSGR-11.14-IOS: the time follows the locale's hour cycle instead of a forced "HH:mm". ICU may put a narrow
    /// no-break space before the day period, so only the prefix and suffix are pinned.
    func testTimesFollowTheLocalesHourCycle() {
        let american = ConversationPresenter(calendar: Self.calendar, locale: Locale(identifier: "en_US"), tintCount: 5)
        let time = american.time(at(14, 2))
        XCTAssertTrue(time.hasPrefix("2:02"), time)
        XCTAssertTrue(time.hasSuffix("PM"), time)
        XCTAssertEqual(presenter.time(at(14, 2)), "14:02", "a 24-hour locale keeps 24-hour times")
        let row = american.row(for: message(.outgoing, status: .read), peerName: "Mara")
        XCTAssertTrue(row.caption.hasPrefix("2:02") && row.caption.hasSuffix("PM · Read"), row.caption)
    }

    /// MSGR-11.14-IOS: a quote whose author is neither the peer nor one of our sent messages never reads as "You".
    func testAQuoteByAnUnknownAuthorReadsUnknown() {
        let row = presenter.row(
            for: message(.incoming, quote: QuotePreview(author: .unknown, text: "forged")),
            peerName: "Mara Okafor"
        )
        XCTAssertEqual(row.quoteAuthor, "Unknown")
        XCTAssertEqual(row.quoteAuthor, ConversationPresenter.unknownName)
        XCTAssertEqual(row.quoteText, "forged")
    }

    func testQuoteAuthorsAreYouOrThePeersName() {
        let peer = presenter.row(
            for: message(.outgoing, quote: QuotePreview(author: .peer, text: "Did it come?")),
            peerName: "Mara Okafor"
        )
        XCTAssertEqual(peer.quoteAuthor, "Mara Okafor")
        XCTAssertEqual(peer.quoteText, "Did it come?")
        let mine = presenter.row(
            for: message(.incoming, quote: QuotePreview(author: .me, text: nil)),
            peerName: "Mara Okafor"
        )
        XCTAssertEqual(mine.quoteAuthor, "You")
        XCTAssertEqual(mine.quoteText, "")
        XCTAssertNil(presenter.row(for: message(.incoming), peerName: "Mara").quoteAuthor)
    }

    func testSystemRowsShowTheirTextOrUnsupported() {
        let timer = presenter.row(
            for: message(.outgoing, kind: .system, body: "You set disappearing messages to 1 week"),
            peerName: "Mara"
        )
        XCTAssertEqual(timer.kind, .system)
        XCTAssertEqual(timer.text, "You set disappearing messages to 1 week")
        XCTAssertEqual(timer.caption, "")
        XCTAssertFalse(timer.isQuotable)
        let unsupported = presenter.row(
            for: message(.incoming, kind: .system, system: .unsupported, body: nil),
            peerName: "Mara"
        )
        XCTAssertEqual(unsupported.text, "Unsupported message")
        XCTAssertNil(unsupported.action, "an unsupported row offers no action")
        XCTAssertNil(timer.action)
    }

    /// MSGR-4.7-IOS AC5: an envelope that failed to decrypt reads "Undecryptable message" and offers Reset secure
    /// session; its (absent) body is never shown.
    func testAnUndecryptableRowOffersResetSecureSession() {
        let row = presenter.row(
            for: message(.incoming, kind: .system, system: .undecryptable, body: nil),
            peerName: "Mara"
        )
        XCTAssertEqual(row.kind, .system)
        XCTAssertEqual(row.text, "Undecryptable message")
        XCTAssertEqual(row.text, ConversationPresenter.undecryptableText)
        XCTAssertEqual(row.action, .resetSecureSession)
        XCTAssertEqual(row.caption, "")
        XCTAssertFalse(row.isQuotable)
        XCTAssertEqual(ConversationPresenter.resetSecureSessionTitle, "Reset secure session")
    }

    /// MSGR-8.8-IOS: a missed call's row names its media kind and the peer by the conversation's name only, and draws
    /// that kind's glyph; it offers nothing and cannot be quoted.
    @MainActor
    func testMissedCallRowsNameTheirKindAndThePeer() {
        let voice = presenter.row(
            for: message(.incoming, kind: .system, system: .missedVoiceCall, body: "Missed voice call"),
            peerName: "Mara Okafor"
        )
        let video = presenter.row(
            for: message(.incoming, kind: .system, system: .missedVideoCall, body: "Missed video call"),
            peerName: ConversationPresenter.unknownName
        )

        XCTAssertEqual(voice.kind, .system)
        XCTAssertEqual(voice.text, "Missed voice call from Mara Okafor")
        XCTAssertEqual(voice.missedCall, .voice)
        XCTAssertEqual(MessageBubbleView.systemGlyph(for: voice), "phone.arrow.down.left")
        XCTAssertEqual(video.text, "Missed video call from Unknown")
        XCTAssertEqual(video.missedCall, .video)
        XCTAssertEqual(MessageBubbleView.systemGlyph(for: video), "video")
        XCTAssertNil(voice.action)
        XCTAssertFalse(voice.isQuotable)
        XCTAssertNil(presenter.row(for: message(.incoming), peerName: "Mara").missedCall)
    }

    /// MSGR-2.7-IOS: an identity change reads "Your safety number with <name> has changed", is a shielded system row
    /// and offers no Reset secure session.
    func testAnIdentityChangeRowNamesThePeer() {
        let row = presenter.row(
            for: message(.incoming, kind: .system, system: .identityChanged, body: nil),
            peerName: "Mara Okafor"
        )
        XCTAssertEqual(row.kind, .system)
        XCTAssertEqual(row.text, "Your safety number with Mara Okafor has changed")
        XCTAssertTrue(row.isSafetyNumberChange)
        XCTAssertNil(row.action)
        XCTAssertFalse(row.isQuotable)
        XCTAssertEqual(MessageBubbleView.systemGlyph(for: row), "checkmark.shield")
        XCTAssertFalse(presenter.row(for: message(.incoming), peerName: "Mara Okafor").isSafetyNumberChange)
        XCTAssertEqual(ConversationPresenter.acceptSafetyNumberTitle, "Accept new safety number")
        XCTAssertEqual(ConversationPresenter.acceptSafetyNumberFailedText, "Could not save. Try again.")
        XCTAssertEqual(ConversationPresenter.acceptSafetyNumberFailedText, SafetyNumberPresenter.writeFailedText)
        XCTAssertEqual(
            ConversationPresenter.acceptFailedAnnouncement(previous: false, current: true),
            "Could not save. Try again."
        )
        XCTAssertNil(ConversationPresenter.acceptFailedAnnouncement(previous: true, current: false))
        XCTAssertNil(ConversationPresenter.acceptFailedAnnouncement(previous: false, current: false))
        XCTAssertNil(ConversationPresenter.acceptFailedAnnouncement(previous: true, current: true))
        XCTAssertEqual(ConversationPresenter.verifySafetyNumberTitle, "Verify safety number")
    }

    func testTheHeaderBadgeFollowsTheSnapshot() {
        let verified = presenter.header(for: ConversationSnapshot(
            id: "mara-okafor",
            title: "Mara Okafor",
            isVerified: true,
            timerSeconds: nil,
            typingSince: nil,
            messages: []
        ))
        XCTAssertTrue(verified.isVerified)
    }

    /// MSGR-5.3-IOS: the header subtitle reads "Disappears after <label>" while a timer is set.
    func testTheHeaderSubtitleNamesTheTimer() {
        func subtitle(_ seconds: Int?) -> String {
            presenter.header(for: ConversationSnapshot(
                id: "mara-okafor",
                title: "Mara Okafor",
                isVerified: false,
                timerSeconds: seconds,
                typingSince: nil,
                messages: []
            )).subtitle
        }
        XCTAssertEqual(subtitle(604_800), "Disappears after 1 week")
        XCTAssertEqual(subtitle(30), "Disappears after 30 seconds")
        XCTAssertEqual(subtitle(5400), "Disappears after 90 minutes")
        XCTAssertEqual(subtitle(0), "")
        XCTAssertEqual(subtitle(nil), "")
    }

    func testTheTypingRowUsesTheFirstName() {
        XCTAssertEqual(ConversationPresenter.typingText(name: "Mara Okafor"), "Mara is typing")
        XCTAssertEqual(ConversationPresenter.typingText(name: "Dad"), "Dad is typing")
    }

    /// MSGR-4.17-IOS: the typing row is announced once, as it appears — never on a refresh or as it goes.
    func testTheTypingRowIsAnnouncedOnlyWhenItAppears() {
        XCTAssertEqual(
            ConversationPresenter.typingAnnouncement(previous: nil, current: "Mara is typing"),
            "Mara is typing"
        )
        XCTAssertNil(ConversationPresenter.typingAnnouncement(previous: "Mara is typing", current: "Mara is typing"))
        XCTAssertNil(ConversationPresenter.typingAnnouncement(previous: "Mara is typing", current: nil))
        XCTAssertNil(ConversationPresenter.typingAnnouncement(previous: nil, current: nil))
    }

    func testTheHeaderMatchesTheChatRow() {
        let header = presenter.header(for: ConversationSnapshot(
            id: "mara-okafor",
            title: " Mara Okafor ",
            isVerified: false,
            timerSeconds: nil,
            typingSince: nil,
            messages: []
        ))
        XCTAssertEqual(header.name, "Mara Okafor")
        XCTAssertEqual(header.initials, "MO")
        XCTAssertEqual(header.tintIndex, AvatarMonogramProbe.chatRowTint, "the header tint differs from the chat row's")
        XCTAssertFalse(header.isVerified)
        XCTAssertEqual(header.subtitle, "", "no timer subtitle while the timer is Off")
        let untitled = presenter.header(for: ConversationSnapshot(
            id: "x",
            title: nil,
            isVerified: false,
            timerSeconds: nil,
            typingSince: nil,
            messages: []
        ))
        XCTAssertEqual(untitled.name, "Unknown")
    }
}

/// MSGR-21.5-IOS: the new-messages pill's count, copy, announcement and the arrival decision behind it.
extension ConversationPresenterTests {
    func testReceivedMessagesCountOnlyWhileTheReaderIsAwayFromTheBottom() {
        var pill = ConversationPresenter.NewMessages()
        pill.arrived(1, isAtBottom: false)
        XCTAssertEqual(pill.count, 1)
        pill.arrived(1, isAtBottom: false)
        XCTAssertEqual(pill.count, 2, "a second /receive in history reads 2")
        pill.cleared()
        XCTAssertEqual(pill.count, 0, "reaching the bottom clears the count")
        pill.arrived(1, isAtBottom: true)
        XCTAssertEqual(pill.count, 0, "an arrival at the bottom is not new")
        pill.arrived(1, isAtBottom: false)
        XCTAssertEqual(pill.count, 1, "leaving the bottom again counts from 0")
        pill.arrived(0, isAtBottom: false)
        XCTAssertEqual(pill.count, 1)
    }

    func testThePillReadsOneNewMessageThenNNewMessages() {
        XCTAssertNil(ConversationPresenter.newMessagesText(count: 0), "no pill without a new message")
        XCTAssertEqual(ConversationPresenter.newMessagesText(count: 1), "1 new message")
        XCTAssertEqual(ConversationPresenter.newMessagesText(count: 2), "2 new messages")
        XCTAssertEqual(ConversationPresenter.newMessagesText(count: 12), "12 new messages")
    }

    func testThePillIsAnnouncedAsItAppearsAndChangesButNotAsItGoes() {
        XCTAssertEqual(
            ConversationPresenter.newMessagesAnnouncement(previous: nil, current: "1 new message"),
            "1 new message"
        )
        XCTAssertEqual(
            ConversationPresenter.newMessagesAnnouncement(previous: "1 new message", current: "2 new messages"),
            "2 new messages"
        )
        XCTAssertNil(ConversationPresenter.newMessagesAnnouncement(previous: "2 new messages", current: nil))
        XCTAssertNil(ConversationPresenter.newMessagesAnnouncement(previous: "1 new message", current: "1 new message"))
    }

    func testThePillsAnnouncementIsPoliteSoItNeverInterruptsVoiceOver() {
        let speech = ConversationPresenter.newMessagesSpeech("2 new messages")
        XCTAssertEqual(String(speech.characters), "2 new messages")
        XCTAssertEqual(speech.runs.count, 1, "the priority does not cover the whole announcement")
        XCTAssertEqual(speech.accessibilitySpeechAnnouncementPriority, .low, "the announcement would interrupt speech")
    }

    func testOpeningTheConversationIsNeverAnArrival() {
        let rows = [Self.row("a", .incoming), Self.row("b", .incoming)]
        XCTAssertEqual(
            ConversationPresenter.arrival(previousLastID: nil, rows: rows, isAtBottom: false),
            .initial,
            "the first rows load lands at the newest row and counts nothing"
        )
        XCTAssertEqual(
            ConversationPresenter.arrival(previousLastID: "b", rows: rows, isAtBottom: false),
            .initial,
            "an unchanged last row (the onChange's initial call) is no arrival"
        )
    }

    func testAMessageReceivedInHistoryStaysAndCountsOnlyTheAppendedReceivedRows() {
        let rows = [
            Self.row("a", .incoming), Self.row("b", .outgoing), Self.row("c", .incoming), Self.row("d", .incoming),
        ]
        XCTAssertEqual(
            ConversationPresenter.arrival(previousLastID: "c", rows: rows, isAtBottom: false),
            .stay(incoming: 1)
        )
        XCTAssertEqual(
            ConversationPresenter.arrival(previousLastID: "a", rows: rows, isAtBottom: false),
            .stay(incoming: 2),
            "only the received rows appended past the previous last row count"
        )
    }

    func testSentAtTheBottomAndRemovedLastRowsFollowAsBefore() {
        let received = [Self.row("a", .incoming), Self.row("b", .incoming)]
        XCTAssertEqual(
            ConversationPresenter.arrival(previousLastID: "a", rows: received, isAtBottom: true),
            .follow,
            "a message received at the bottom still follows"
        )
        let sent = [Self.row("a", .incoming), Self.row("b", .outgoing)]
        XCTAssertEqual(
            ConversationPresenter.arrival(previousLastID: "a", rows: sent, isAtBottom: false),
            .follow,
            "a message sent while reading history still scrolls to it (MSGR-4.11-IOS)"
        )
        XCTAssertEqual(
            ConversationPresenter.arrival(previousLastID: "gone", rows: received, isAtBottom: false),
            .follow,
            "a last row that was removed is not a received message"
        )
    }

    private static func row(_ id: String, _ kind: ConversationRow.Kind) -> ConversationRow {
        ConversationRow(
            id: id,
            kind: kind,
            text: "Body",
            caption: "14:02",
            quoteAuthor: nil,
            quoteText: nil,
            action: nil,
            isSafetyNumberChange: false
        )
    }
}

/// The chat list's tint for `mara-okafor` (`ChatRowPresenter.tintIndex`, pinned in MsgrCore's AvatarMonogramTests).
private enum AvatarMonogramProbe {
    static let chatRowTint = 4
}
