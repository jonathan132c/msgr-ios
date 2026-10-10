import Foundation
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
    /// "14:06", "Yesterday", "Mon", "3 Sep", "Pinned" (note to self), or "" before the first message.
    public let timeLabel: String
    /// "Draft: …" when a draft exists, else the latest message's plaintext body, else "".
    public let preview: String
    /// The unread count as text, or nil when nothing is unread (no badge).
    public let badgeText: String?
    /// `<name>, <time>[, <n> unread]`.
    public let accessibilityLabel: String
    /// The folder the conversation is filed under, for the context menu.
    public let folderID: String?

    /// Whether the row shows the unread treatment (accent time, badge).
    public var isUnread: Bool {
        badgeText != nil
    }
}

/// Maps a storage `ChatListEntry` to a `ChatRow`. Pure: the clock, calendar and locale are passed in, so the same
/// entry always formats the same way in tests.
public struct ChatRowPresenter: Sendable {
    /// The name shown for a conversation without a title.
    public static let unknownName = "Unknown"
    /// The request row's second line (design/msgr/Main.dc.html).
    public static let requestSubtitle = "Accept, block or report before they see anything"

    public let now: Date
    public let calendar: Calendar
    public let locale: Locale
    public let tintCount: Int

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
    }

    /// The request row's first line: "1 message request", "3 message requests".
    public static func requestTitle(count: Int) -> String {
        count == 1 ? "1 message request" : "\(count) message requests"
    }

    public func row(for entry: ChatListEntry) -> ChatRow {
        let name = Self.name(for: entry)
        let time = timeLabel(for: entry)
        let badge = entry.unreadCount > 0 ? String(entry.unreadCount) : nil
        var label = time.isEmpty ? name : "\(name), \(time)"
        if entry.unreadCount > 0 {
            label += ", \(entry.unreadCount) unread"
        }
        return ChatRow(
            id: entry.id,
            name: name,
            initials: Self.initials(for: name),
            isNoteToSelf: entry.kind == .noteToSelf,
            tintIndex: Self.tintIndex(for: entry.id, count: tintCount),
            timeLabel: time,
            preview: Self.preview(for: entry),
            badgeText: badge,
            accessibilityLabel: label,
            folderID: entry.folderID
        )
    }

    /// The trimmed title, or "Unknown". Reads only the title: a row has no other name source, so it can never fall
    /// back to a number or an aci.
    public static func name(for entry: ChatListEntry) -> String {
        let trimmed = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? unknownName : trimmed
    }

    /// The first letters of the first two words, or the first two letters of a single word, uppercased.
    public static func initials(for name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        let letters = if words.count >= 2 {
            String(words[0].prefix(1)) + String(words[1].prefix(1))
        } else {
            String(words.first?.prefix(2) ?? "")
        }
        return letters.uppercased()
    }

    /// A stable index in `0 ..< count`: 64-bit FNV-1a over the id's UTF-8 bytes (never `hashValue`, which is seeded
    /// per process), so a conversation keeps its tint across launches.
    public static func tintIndex(for id: String, count: Int) -> Int {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Int(hash % UInt64(max(count, 1)))
    }

    /// "Draft: <draft>" when a non-blank draft exists, else the latest body, else "".
    public static func preview(for entry: ChatListEntry) -> String {
        if let draft = entry.draft, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Draft: \(draft)"
        }
        return entry.latestBody ?? ""
    }

    /// "Pinned" for the pinned note to self; otherwise HH:mm today, "Yesterday", the short weekday within the last
    /// six days, else "d MMM"; "" before the first message.
    public func timeLabel(for entry: ChatListEntry) -> String {
        if entry.kind == .noteToSelf, entry.pinned {
            return "Pinned"
        }
        guard let milliseconds = entry.lastMessageAt else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        switch days {
        case ...0:
            return format(date, "HH:mm")
        case 1:
            return "Yesterday"
        case 2 ... 6:
            return format(date, "EEE")
        default:
            return format(date, "d MMM")
        }
    }

    private func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
