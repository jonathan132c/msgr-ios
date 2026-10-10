import Foundation
import MsgrCore
import MsgrDesign
import MsgrStorage

/// One row of the message list, fully formatted for display: what the row draws and what VoiceOver reads. Built only
/// by `ConversationPresenter`.
public struct ConversationRow: Equatable, Sendable, Identifiable {
    /// Where and how the row draws.
    public enum Kind: Equatable, Sendable {
        /// A received text: left, on `surface2`, its time beneath.
        case incoming
        /// A sent text: right, on `accent`, its status line beneath.
        case outgoing
        /// A centred, muted system line (timer changes, unsupported messages).
        case system
    }

    public let id: String
    public let kind: Kind
    /// The body (or the system line's text).
    public let text: String
    /// "13:58" under an incoming bubble; "14:02 · Read" under an outgoing one; "" on a system row.
    public let caption: String
    /// The quoted author's name ("You" or the peer's name), when the row quotes a message.
    public let quoteAuthor: String?
    /// The quoted text, when the row quotes a message.
    public let quoteText: String?
    /// Whether the row can be swiped to quote (texts only).
    public var isQuotable: Bool {
        kind != .system
    }

    /// `<text>, <caption>` (plus `, replying to <author>: <quote>` for a quoted reply).
    public var accessibilityLabel: String {
        var label = caption.isEmpty ? text : "\(text), \(caption)"
        if let quoteAuthor {
            label += ", replying to \(quoteAuthor): \(quoteText ?? "")"
        }
        return label
    }
}

/// The header as the screen draws it.
public struct ConversationHeaderContent: Equatable, Sendable {
    public let name: String
    public let initials: String
    /// Index into `MsgrColor.avatarTints`, the same as the conversation's chat-list row.
    public let tintIndex: Int
    public let isVerified: Bool
    /// "Disappears after 1 week" once MSGR-5.3-IOS sets a timer; "" before.
    public let subtitle: String
}

/// Maps a storage `ConversationSnapshot` to what the screen shows. Pure: the calendar and locale are passed in, so the
/// same snapshot always formats the same way in tests.
public struct ConversationPresenter: Sendable {
    /// The name shown for a conversation without a title. Never a number or an aci.
    public static let unknownName = "Unknown"
    /// The quoted author when the quoted message is this device's.
    public static let selfName = "You"
    /// The system row an unsupported content document is stored as.
    public static let unsupportedText = "Unsupported message"

    public let calendar: Calendar
    public let locale: Locale
    public let tintCount: Int

    public init(calendar: Calendar, locale: Locale, tintCount: Int = MsgrColor.avatarTints.count) {
        self.calendar = calendar
        self.locale = locale
        self.tintCount = max(tintCount, 1)
    }

    public func header(for snapshot: ConversationSnapshot) -> ConversationHeaderContent {
        let name = Self.name(snapshot.title)
        return ConversationHeaderContent(
            name: name,
            initials: AvatarMonogram.initials(for: name),
            tintIndex: AvatarMonogram.tintIndex(for: snapshot.id, count: tintCount),
            isVerified: snapshot.isVerified,
            // The timer subtitle ("Disappears after 1 week") lands with MSGR-5.3-IOS.
            subtitle: ""
        )
    }

    public func rows(for snapshot: ConversationSnapshot) -> [ConversationRow] {
        let peer = Self.name(snapshot.title)
        return snapshot.messages.map { row(for: $0, peerName: peer) }
    }

    public func row(for message: ConversationMessage, peerName: String) -> ConversationRow {
        let time = time(message.timestamp)
        if message.kind == .system {
            let text = message.systemType == .unsupported ? Self.unsupportedText : (message.body ?? "")
            return ConversationRow(
                id: message.id,
                kind: .system,
                text: text,
                caption: "",
                quoteAuthor: nil,
                quoteText: nil
            )
        }
        let outgoing = message.direction == .outgoing
        return ConversationRow(
            id: message.id,
            kind: outgoing ? .outgoing : .incoming,
            text: message.body ?? "",
            caption: outgoing ? Self.statusLine(time: time, status: message.status) : time,
            quoteAuthor: message.quote.map { $0.author == .me ? Self.selfName : peerName },
            quoteText: message.quote.map { $0.text ?? "" }
        )
    }

    /// "<time>" while pending, then "<time> · Sent", "· Delivered", "· Read".
    public static func statusLine(time: String, status: MessageStatus?) -> String {
        switch status {
        case nil: time
        case .sent: "\(time) · Sent"
        case .delivered: "\(time) · Delivered"
        case .read: "\(time) · Read"
        }
    }

    /// "<first word of the name> is typing" ("Mara is typing").
    public static func typingText(name: String) -> String {
        let first = name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
        return "\(first) is typing"
    }

    /// The trimmed title, or "Unknown".
    public static func name(_ title: String?) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? unknownName : trimmed
    }

    /// "HH:mm" in the presenter's calendar, time zone and locale.
    public func time(_ milliseconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000))
    }
}
