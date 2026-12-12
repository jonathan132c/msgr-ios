import Foundation
@testable import MsgrChatsFeature
import MsgrStorage
import XCTest

/// The pure row formatting: names, initials, tints, time labels, previews, badges and VoiceOver labels.
final class ChatRowPresenterTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private let presenter = ChatRowPresenter(
        now: ChatListFixture.artboardNow(calendar: calendar),
        calendar: calendar,
        locale: Locale(identifier: "en_US_POSIX"),
        tintCount: 5
    )

    private func at(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Int64 {
        let day = Self.calendar.startOfDay(for: presenter.now)
        let shifted = Self.calendar.date(byAdding: .day, value: -daysAgo, to: day) ?? day
        let date = Self.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: shifted) ?? shifted
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    private func entry(
        id: String = "c",
        kind: ConversationKind = .direct,
        title: String? = "Mara Okafor",
        unread: Int = 0,
        pinned: Bool = false,
        at: Int64? = nil,
        body: String? = nil,
        draft: String? = nil,
        verified: Bool = false
    ) -> ChatListEntry {
        ChatListEntry(
            id: id,
            kind: kind,
            title: title,
            unreadCount: unread,
            pinned: pinned,
            folderID: nil,
            lastMessageAt: at,
            latestBody: body,
            draft: draft,
            isVerified: verified
        )
    }

    func testInitials() {
        XCTAssertEqual(ChatRowPresenter.initials(for: "Mara Okafor"), "MO")
        XCTAssertEqual(ChatRowPresenter.initials(for: "Tenants Union"), "TU")
        XCTAssertEqual(ChatRowPresenter.initials(for: "jonas  reyes lal"), "JR")
        XCTAssertEqual(ChatRowPresenter.initials(for: "Family"), "FA")
        XCTAssertEqual(ChatRowPresenter.initials(for: "Q"), "Q")
    }

    func testTintIndexIsAStableFNV1aHashInRange() {
        // FNV-1a 64 of "a" is 0xAF63DC4C8601EC8C; mod 5 = 3. Pinned so a change to the hash (or a switch to the
        // per-process-seeded hashValue) goes red.
        XCTAssertEqual(ChatRowPresenter.tintIndex(for: "a", count: 5), Int(UInt64(0xAF63_DC4C_8601_EC8C) % 5))
        for id in ["mara-okafor", "dad", "family", UUID().uuidString] {
            let index = ChatRowPresenter.tintIndex(for: id, count: 5)
            XCTAssertTrue((0 ..< 5).contains(index))
            XCTAssertEqual(index, ChatRowPresenter.tintIndex(for: id, count: 5))
        }
    }

    func testTimeLabels() {
        XCTAssertEqual(presenter.timeLabel(for: entry(at: at(0, 14, 6))), "14:06")
        XCTAssertEqual(presenter.timeLabel(for: entry(at: at(0, 0, 1))), "00:01")
        XCTAssertEqual(presenter.timeLabel(for: entry(at: at(1, 23, 59))), "Yesterday")
        XCTAssertEqual(presenter.timeLabel(for: entry(at: at(2, 9, 0))), "Mon")
        XCTAssertEqual(presenter.timeLabel(for: entry(at: at(6, 9, 0))), "Thu")
        XCTAssertEqual(presenter.timeLabel(for: entry(at: at(7, 9, 0))), "Sep 30")
        XCTAssertEqual(presenter.timeLabel(for: entry(at: nil)), "")
    }

    /// MSGR-34.2-IOS: the conversation label's cutoffs in short form, at the ticket's pinned now (Thursday 2026-12-10
    /// 15:00 UTC): today the time, yesterday, 2 to 6 days the short weekday, 7 or more "MMM d", another year with it.
    func testTimeLabelsFollowTheTicketsCutoffsInShortForm() throws {
        let utc = Self.calendar
        let now = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15)))
        let pinned = ChatRowPresenter(now: now, calendar: utc, locale: Locale(identifier: "en_US_POSIX"))
        func label(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> String {
            let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
            let sent = try XCTUnwrap(utc.date(from: components))
            return pinned.timeLabel(for: entry(at: Int64(sent.timeIntervalSince1970 * 1000)))
        }

        XCTAssertEqual(try label(2026, 12, 10, 14, 2), "14:02")
        XCTAssertEqual(try label(2026, 12, 9, 23, 30), "Yesterday")
        XCTAssertEqual(try label(2026, 12, 7, 14, 2), "Mon")
        XCTAssertEqual(try label(2026, 12, 4, 14, 2), "Fri", "6 days ago is still a weekday")
        XCTAssertEqual(try label(2026, 12, 3, 14, 2), "Dec 3", "7 days ago is month and day")
        XCTAssertEqual(try label(2025, 12, 6, 14, 2), "Dec 6, 2025")
        XCTAssertEqual(pinned.timeLabel(for: entry(at: nil)), "")
    }

    /// MSGR-11.13-IOS: the presenter's formatters are built once and shared by every row, so formatting one pattern
    /// must leave nothing behind for the next.
    func testOnePresenterFormatsInterleavedPatternsConsistently() {
        let entries = [at(0, 14, 6), at(2, 9, 0), at(7, 9, 0), at(0, 0, 1), at(6, 9, 0), at(0, 14, 6)]
            .map { entry(at: $0) }

        XCTAssertEqual(entries.map(presenter.timeLabel(for:)), ["14:06", "Mon", "Sep 30", "00:01", "Thu", "14:06"])
        XCTAssertEqual(
            entries.reversed().map(presenter.timeLabel(for:)),
            ["14:06", "Thu", "00:01", "Sep 30", "Mon", "14:06"]
        )
    }

    /// The cached formatters still take the presenter calendar's time zone, not the process's.
    func testTimesFormatInThePresentersCalendarTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 7, hour: 15)))
        let sent = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 7, hour: 9, minute: 5)))
        let auckland = ChatRowPresenter(now: now, calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))

        XCTAssertEqual(auckland.timeLabel(for: entry(at: Int64(sent.timeIntervalSince1970 * 1000))), "09:05")
    }

    func testPinnedNoteToSelfReadsPinned() {
        let note = entry(kind: .noteToSelf, title: "Note to Self", pinned: true, at: at(0, 9, 30))
        XCTAssertEqual(presenter.timeLabel(for: note), "Pinned")
        XCTAssertTrue(presenter.row(for: note).isNoteToSelf)
        XCTAssertEqual(presenter.timeLabel(for: entry(pinned: true, at: at(0, 14, 6))), "14:06", "only note to self")
    }

    func testDraftTakesPrecedenceOverTheLatestBody() {
        XCTAssertEqual(presenter.row(for: entry(body: "See you", draft: "I can cover")).preview, "Draft: I can cover")
        XCTAssertEqual(presenter.row(for: entry(body: "See you", draft: "  ")).preview, "See you")
        XCTAssertEqual(presenter.row(for: entry(body: nil)).preview, "")
    }

    func testACaptionlessAttachmentPreviewsItsSummary() {
        func preview(_ summary: AttachmentSummary?, body: String? = nil, draft: String? = nil) -> String {
            let entry = ChatListEntry(
                id: "c",
                kind: .direct,
                title: "Mara",
                unreadCount: 0,
                pinned: false,
                folderID: nil,
                lastMessageAt: 1,
                latestBody: body,
                draft: draft,
                latestAttachment: summary
            )
            return presenter.row(for: entry).preview
        }
        XCTAssertEqual(preview(.photo), "Photo")
        XCTAssertEqual(preview(.viewOncePhoto), "View-once photo")
        XCTAssertEqual(preview(.voiceMessage), "Voice message")
        XCTAssertEqual(preview(.file(name: "contract.pdf")), "contract.pdf")
        XCTAssertEqual(preview(.file(name: nil)), "File")
        XCTAssertEqual(preview(.photo, body: "look"), "look", "a caption wins")
        XCTAssertEqual(preview(.photo, draft: "hm"), "Draft: hm")
        XCTAssertEqual(preview(nil), "")
    }

    func testBadgeAndVoiceOverLabel() {
        let unread = presenter.row(for: entry(unread: 2, at: at(0, 14, 6), body: "Call me"))
        XCTAssertEqual(unread.badgeText, "2")
        XCTAssertTrue(unread.isUnread)
        XCTAssertEqual(unread.accessibilityLabel, "Mara Okafor, 14:06, 2 unread")

        let read = presenter.row(for: entry(title: "Dad", at: at(0, 11, 15)))
        XCTAssertNil(read.badgeText)
        XCTAssertEqual(read.accessibilityLabel, "Dad, 11:15")
    }

    /// MSGR-30.1-IOS: the single row label describes the verified avatar and keeps typing last.
    func testOnlyAVerifiedContactsRowIsVerified() {
        let undated = presenter.row(for: entry(title: "Dad", verified: true))
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: undated, avatar: .initials),
            "Dad, initials, safety number verified"
        )

        let contact = entry(unread: 1, at: at(0, 14, 6), body: "Call me", verified: true)
        let verified = presenter.row(for: contact)
        XCTAssertTrue(verified.isVerified)
        XCTAssertEqual(verified.preview, "Call me")
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: verified, avatar: .initials),
            "Mara Okafor, 14:06, 1 unread, initials, safety number verified"
        )
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: verified, avatar: .image),
            "Mara Okafor, 14:06, 1 unread, profile picture, safety number verified"
        )
        let typing = presenter.row(for: contact, typers: ChatListTypers(firstNames: ["Mara"]))
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: typing, avatar: .initials),
            "Mara Okafor, 14:06, 1 unread, initials, safety number verified, typing"
        )

        let unverified = presenter.row(for: entry(at: at(0, 14, 6)))
        XCTAssertFalse(unverified.isVerified)
        XCTAssertEqual(unverified.accessibilityLabel, "Mara Okafor, 14:06")
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: unverified, avatar: .image),
            "Mara Okafor, 14:06, profile picture"
        )
    }

    func testAnUntitledConversationIsUnknownAndNeverShowsDigits() {
        let row = presenter.row(for: entry(title: nil, unread: 0, at: nil, body: nil))
        XCTAssertEqual(row.name, "Unknown")
        XCTAssertEqual(row.accessibilityLabel, "Unknown")
        XCTAssertEqual(presenter.row(for: entry(title: "   ")).name, "Unknown")
        XCTAssertNil(row.name.rangeOfCharacter(from: .decimalDigits))
    }

    func testRequestCopy() {
        XCTAssertEqual(ChatRowPresenter.requestTitle(count: 1), "1 message request")
        XCTAssertEqual(ChatRowPresenter.requestTitle(count: 3), "3 message requests")
        XCTAssertEqual(ChatRowPresenter.requestSubtitle, "Accept, block or report before they see anything")
    }

    /// MSGR-32.12-IOS: the iPad column's banner reads the artboard's shorter line; the compact list's stays as it was.
    func testTheIPadBannerSubtitleIsTheArtboardsAndTheCompactOneIsUnchanged() {
        XCTAssertEqual(ChatRowPresenter.requestBannerSubtitle, "Accept, block or report first")
        XCTAssertEqual(ChatRowPresenter.requestSubtitle, "Accept, block or report before they see anything")
        XCTAssertNotEqual(ChatRowPresenter.requestBannerSubtitle, ChatRowPresenter.requestSubtitle)
    }
}
