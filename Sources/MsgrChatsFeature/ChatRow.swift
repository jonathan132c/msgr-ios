import Foundation
import MsgrCore
import MsgrDesign
import MsgrStorage

/// Which conversations the chip row selects.
public enum ChatFilter: Hashable, Sendable {
    /// Every conversation (the request row shows here).
    case all
    /// Only conversations with unread messages.
    case unread
    /// Only conversations filed under the folder with this `folders.id`.
    case folder(String)
}

/// One conversation row, fully formatted for display: what the row draws and what VoiceOver reads. Built only by
/// `ChatRowPresenter`, so every rule about names, times and previews lives in one pure, tested place.
public struct ChatRow: Equatable, Sendable, Identifiable {
    public let id: String
    /// The display name; "Unknown" when the conversation has no title. Never a number or an aci.
    public let name: String
    /// Two uppercase letters for the avatar.
    public let initials: String
    /// The note-to-self conversation draws a document icon instead of initials.
    public let isNoteToSelf: Bool
    /// Index into `MsgrColor.avatarTints`, stable for a conversation id across launches.
    public let tintIndex: Int
    /// "14:06", "Yesterday", "Mon", "Sep 3", "Sep 3, 2025", "Pinned" (note to self), or "" before the first message.
    public let timeLabel: String
    /// "Draft: …" when a draft exists, else the latest message's plaintext body, else "".
    public let preview: String
    /// The unread count as text, or nil when nothing is unread (no badge).
    public let badgeText: String?
    /// `<name>, <time>[, <n> unread]`.
    public let accessibilityLabel: String
    /// The folder the conversation is filed under, for the context menu.
    public let folderID: String?
    /// The peer's safety number was verified (MSGR-2.7-IOS): the avatar carries the seal. False
    /// for an unverified, changed or key-less contact, a group and note to self.
    public let isVerified: Bool
    /// The peer's decrypted profile picture (MSGR-2.15-IOS) — or, for a group, the group photo (MSGR-6.16-IOS) — drawn
    /// instead of the initials when it decodes; nil (the initials placeholder) when there is none, the peer's key is
    /// not shared yet, or note to self.
    public let avatar: Data?
    /// While someone types in the conversation (MSGR-22.4-IOS): "typing" for a direct row, "<First> is typing" /
    /// "<First> and <First> are typing" / "N people are typing" for a group. It replaces the preview line; nil while
    /// nobody types or the row never shows typing (muted, blocked, note to self).
    public internal(set) var typingText: String?
    /// A group conversation (MSGR-6.16-IOS): its picture is the group photo, read as such by VoiceOver.
    public internal(set) var isGroup = false
    /// MSGR-33.10-IOS: the other side requires screenshot blocking here (the peer's requirement, or the group's flag).
    /// The row is locked — "Locked: screenshots allowed" instead of its preview — while this device's Block
    /// screenshots is off (`isLocked(blockScreenshots:)`).
    public internal(set) var screenshotRequirementApplies = false
    /// MSGR-33.7-IOS: the peer's phone allows screenshots (their published flag opened to true): the avatar draws the
    /// warning dot. Always false for a group and Note to Self.
    public internal(set) var peerScreenshotsAllowed = false

    /// Whether the row is locked on this device: the requirement applies while screenshots are allowed.
    public func isLocked(blockScreenshots: Bool) -> Bool {
        screenshotRequirementApplies && !blockScreenshots
    }

    /// Whether the row shows the unread treatment (accent time, badge).
    public var isUnread: Bool {
        badgeText != nil
    }

    /// Whether the row's avatar tile is the peer's picture rather than the initials placeholder. A picture that does
    /// not decode is still drawn as the placeholder (`MsgrAvatarView`).
    public var hasAvatarPicture: Bool {
        avatar != nil && !isNoteToSelf
    }
}

/// Maps a storage `ChatListEntry` to a `ChatRow`. Pure: the clock, calendar and locale are passed in, so the same
/// entry always formats the same way in tests.
///
/// Its three time formatters are built once, in `init` (MSGR-11.13-IOS), not once per row: `ChatListModel` builds one
/// presenter per snapshot, so a time-zone or locale change still reaches the next snapshot.
public struct ChatRowPresenter: Sendable {
    /// The name shown for a conversation without a title.
    public static let unknownName = "Unknown"
    /// The request row's second line (design/msgr/Main.dc.html).
    public static let requestSubtitle = "Accept, block or report before they see anything"
    /// The request banner's second line in the iPad chat list column (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html);
    /// the compact `requestSubtitle` is unchanged.
    public static let requestBannerSubtitle = "Accept, block or report first"

    public let now: Date
    public let calendar: Calendar
    public let locale: Locale
    public let tintCount: Int
    private let formatters: ChatTimeFormatters

    public init(
        now: Date,
        calendar: Calendar,
        locale: Locale,
        tintCount: Int = MsgrColor.avatarTints.count
    ) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.tintCount = max(tintCount, 1)
        formatters = ChatTimeFormatters(calendar: calendar, locale: locale)
    }

    /// The request row's first line: "1 message request", "3 message requests".
    public static func requestTitle(count: Int) -> String {
        count == 1 ? "1 message request" : "\(count) message requests"
    }

    public func row(for entry: ChatListEntry) -> ChatRow {
        let name = Self.name(for: entry)
        let time = timeLabel(for: entry)
        let badge = entry.unreadCount > 0 ? String(entry.unreadCount) : nil
        var label = name
        if !time.isEmpty {
            label += ", \(time)"
        }
        if entry.unreadCount > 0 {
            label += ", \(entry.unreadCount) unread"
        }
        var row = ChatRow(
            id: entry.id,
            name: name,
            initials: Self.initials(for: name),
            isNoteToSelf: entry.kind == .noteToSelf,
            tintIndex: Self.tintIndex(for: entry.id, count: tintCount),
            timeLabel: time,
            preview: Self.preview(for: entry),
            badgeText: badge,
            accessibilityLabel: label,
            folderID: entry.folderID,
            isVerified: entry.kind == .direct && entry.isVerified,
            avatar: entry.kind == .noteToSelf ? nil : entry.avatar
        )
        row.isGroup = entry.kind == .group
        row.screenshotRequirementApplies = entry.screenshotRequirementApplies
        row.peerScreenshotsAllowed = entry.kind == .direct && entry.peerScreenshotsAllowed
        return row
    }

    /// MSGR-33.10-IOS: the line a locked row shows in place of its preview (no draft, no typing, no attachment glyph).
    public static let lockedPreview = "Locked: screenshots allowed"

    /// The line `row` draws: `lockedPreview` while it is locked on this device, else its preview.
    public static func previewLine(for row: ChatRow, blockScreenshots: Bool) -> String {
        row.isLocked(blockScreenshots: blockScreenshots) ? lockedPreview : row.preview
    }

    /// What VoiceOver reads for a row's profile picture (MSGR-2.15-IOS).
    public static func avatarLabel(for name: String) -> String {
        "\(name), profile picture"
    }

    /// What VoiceOver reads for `row`'s picture: a group's is its group photo (MSGR-6.16-IOS, Group info's wording).
    public static func avatarLabel(for row: ChatRow) -> String {
        row.isGroup ? "\(row.name), group photo" : avatarLabel(for: row.name)
    }

    /// What VoiceOver reads for a row's placeholder tile: the initials it shows.
    public static func placeholderLabel(for row: ChatRow) -> String {
        if row.isNoteToSelf {
            return "Note to self"
        }
        return row.isGroup ? "\(row.name), no group photo" : "\(row.name), no profile picture"
    }

    /// The picture phrase the row's one label appends while its tile draws the picture.
    private static func picturePhrase(for row: ChatRow) -> String {
        row.isGroup ? "group photo" : "profile picture"
    }

    /// The row speaks the peer's safety-number verification after the avatar it drew, including the initials fallback
    /// when picture bytes do not decode, then (MSGR-11.277-IOS) the "Allows screenshots" flag the tile's dot draws.
    /// Typing stays the trailing phrase. The tile itself is hidden from VoiceOver.
    public static func rowAccessibilityLabel(
        for row: ChatRow,
        avatar: MsgrAvatarState,
        blockScreenshots: Bool = true
    ) -> String {
        var label = row.accessibilityLabel
        if avatar == .image {
            label += ", \(picturePhrase(for: row))"
        } else if row.isVerified {
            label += ", initials"
        }
        if row.isVerified {
            label += ", safety number verified"
        }
        // MSGR-11.277-IOS: the tile (and its warning dot) is hidden from VoiceOver, so the row's one label names the
        // flag; the dot is never a separate, context-free stop.
        if row.peerScreenshotsAllowed {
            label += ", \(MsgrScreenshotWarningDot.label)"
        }
        // MSGR-33.10-IOS: a locked row never speaks the typing copy (nothing of the chat is announced).
        if let typingText = row.typingText, !row.isLocked(blockScreenshots: blockScreenshots) {
            return "\(label), \(typingText)"
        }
        return label
    }

    /// The typing copy (MSGR-22.4-IOS, design/msgr/ChatListTyping.dc.html): exactly "typing" for a direct row; for a
    /// group MsgrCore's shared `GroupTypingCopy` ("<First> is typing", "<First> and <First> are typing", then "N
    /// people are typing" from three). Nil with nobody typing.
    public static func typingText(kind: ConversationKind, typers: ChatListTypers) -> String? {
        let names = typers.firstNames
        guard !names.isEmpty else { return nil }
        guard kind == .group else { return "typing" }
        return GroupTypingCopy.text(firstNames: names)
    }

    /// Whether a row may show typing at all (MSGR-22.4-IOS): never a muted or blocked conversation, never Note to Self.
    /// Message requests are never rows; the Typing indicators preference is applied by the seam.
    public static func showsTyping(_ entry: ChatListEntry) -> Bool {
        !entry.isMuted && !entry.isBlocked && entry.kind != .noteToSelf
    }

    /// `row(for:)` with the conversation's typers applied (MSGR-22.4-IOS).
    public func row(for entry: ChatListEntry, typers: ChatListTypers?) -> ChatRow {
        var row = row(for: entry)
        if let typers, Self.showsTyping(entry) {
            row.typingText = Self.typingText(kind: entry.kind, typers: typers)
        }
        return row
    }

    /// The trimmed title, or "Unknown". Reads only the title: a row has no other name source, so it can never fall
    /// back to a number or an aci.
    public static func name(for entry: ChatListEntry) -> String {
        let trimmed = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? unknownName : trimmed
    }

    /// The first letters of the first two words, or the first two letters of a single word, uppercased
    /// (`AvatarMonogram.initials(for:)`, shared with the conversation header).
    public static func initials(for name: String) -> String {
        AvatarMonogram.initials(for: name)
    }

    /// A stable index in `0 ..< count` (`AvatarMonogram.tintIndex(for:count:)`: FNV-1a over the id, never
    /// `hashValue`), so a conversation keeps its tint across launches and screens.
    public static func tintIndex(for id: String, count: Int) -> Int {
        AvatarMonogram.tintIndex(for: id, count: count)
    }

    /// "Draft: <draft>" when a non-blank draft exists, else the latest body, else the latest attachment's summary
    /// ("Photo", "View-once photo", "Voice message", the file name or "File"; MSGR-5.5-IOS), else "".
    public static func preview(for entry: ChatListEntry) -> String {
        if let draft = entry.draft, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Draft: \(draft)"
        }
        if let body = entry.latestBody, !body.isEmpty {
            return body
        }
        return entry.latestAttachment.map(attachmentPreview) ?? ""
    }

    /// The chat-list line for a caption-less attachment message.
    public static func attachmentPreview(_ summary: AttachmentSummary) -> String {
        switch summary {
        case .photo: "Photo"
        case .viewOncePhoto: "View-once photo"
        case .voiceMessage: "Voice message"
        case .video: "Video"
        case let .file(name): name.flatMap { $0.isEmpty ? nil : $0 } ?? "File"
        }
    }

    /// "Pinned" for the pinned note to self; otherwise (MSGR-34.2-IOS, `CalendarDayBucket`) HH:mm today, "Yesterday",
    /// the short weekday 2 to 6 days ago, else "MMM d", with the year ("MMM d, y") outside the current one; "" before
    /// the first message.
    public func timeLabel(for entry: ChatListEntry) -> String {
        if entry.kind == .noteToSelf, entry.pinned {
            return "Pinned"
        }
        guard let milliseconds = entry.lastMessageAt else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
        switch CalendarDayBucket.bucket(for: date, now: now, calendar: calendar) {
        case .today:
            return formatters.hourMinute.string(from: date)
        case .yesterday:
            return "Yesterday"
        case .recentWeekday:
            return formatters.weekday.string(from: date)
        case .older(sameYear: true):
            return formatters.monthDay.string(from: date)
        case .older(sameYear: false):
            return formatters.monthDayYear.string(from: date)
        }
    }
}

/// The chat list's time formatters ("HH:mm", "EEE", "MMM d", "MMM d, y"), each configured once with the presenter's
/// calendar, its time zone and locale.
///
/// `@unchecked Sendable` because nothing mutates a formatter after `init` and `DateFormatter.string(from:)` is
/// thread-safe (iOS 7+ / macOS 10.9+). Every stored property is an immutable `let`.
private final class ChatTimeFormatters: @unchecked Sendable {
    let hourMinute: DateFormatter
    let weekday: DateFormatter
    let monthDay: DateFormatter
    let monthDayYear: DateFormatter

    init(calendar: Calendar, locale: Locale) {
        hourMinute = Self.formatter("HH:mm", calendar: calendar, locale: locale)
        weekday = Self.formatter("EEE", calendar: calendar, locale: locale)
        monthDay = Self.formatter("MMM d", calendar: calendar, locale: locale)
        monthDayYear = Self.formatter("MMM d, y", calendar: calendar, locale: locale)
    }

    private static func formatter(_ pattern: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter
    }
}
