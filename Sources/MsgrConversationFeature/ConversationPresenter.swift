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
        /// A centred, muted system line (timer changes, unsupported and undecryptable messages, safety-number
        /// changes).
        case system
    }

    /// The one action a system row offers.
    public enum SystemAction: Equatable, Sendable {
        /// Archive the sessions with the peer (an Undecryptable row): "Reset secure session".
        case resetSecureSession
    }

    public let id: String
    public let kind: Kind
    /// The body (or the system line's text).
    public let text: String
    /// One or two emoji in a text-only body. All other rows use their regular presentation.
    var enlargedEmojiCount: Int?
    /// The locale's short time under an incoming bubble ("13:58", "1:58 PM"); that time plus the status under an
    /// outgoing one ("14:02 · Read"); "" on a system row.
    public let caption: String
    /// The quoted author's name ("You", the peer's name, or "Unknown"), when the row quotes a message.
    public let quoteAuthor: String?
    /// The quoted text, when the row quotes a message.
    public let quoteText: String?
    /// The button a system row offers (Reset secure session on an Undecryptable row); nil everywhere else.
    public let action: SystemAction?
    /// A system row recording that the peer's safety number changed (MSGR-2.7-IOS); drawn with a shield.
    public let isSafetyNumberChange: Bool
    /// The message's content timestamp (ms-epoch): the 24 h edit window is measured from it (MSGR-5.7-IOS).
    public var timestamp: Int64 = 0
    /// The body was replaced by an accepted edit; the caption starts "Edited ·" (MSGR-5.7-IOS).
    public var isEdited = false
    /// The reaction pills under the bubble, one per emoji (MSGR-5.7-IOS).
    public var reactions: [ReactionPill] = []
    /// The message is one of the chat's pinned messages (MSGR-5.7-IOS).
    public var isPinned = false
    /// The sender's name above an incoming bubble in a group (MSGR-6.3-IOS); nil elsewhere. Never an aci.
    public var senderName: String?
    /// The message's files, formatted (MSGR-5.5-IOS); empty for a text or a system row.
    public var attachments: [AttachmentRowContent] = []
    /// A missed-call system row (MSGR-8.8-IOS): `.voice` or `.video`, drawn with a handset or camera; nil elsewhere.
    public var missedCall: MissedCallKind?
    /// The text's link-preview card (MSGR-5.13-IOS), or nil.
    public var linkPreview: LinkPreviewCardContent?
    /// A story reply's quote line (MSGR-23.6-IOS): "Story · …", "Your story · …" or "Story no longer available"; nil
    /// on a text that replies to no story.
    public var storyQuote: String?
    /// A Story reaction system row (MSGR-23.6-IOS), drawn with a reaction glyph.
    public var isStoryReaction = false
    /// Whether the row can be swiped to quote: texts, and attachment messages that carry a caption.
    public var isQuotable: Bool {
        kind != .system && (attachments.isEmpty || !text.isEmpty)
    }

    /// `<attachments>, <text>, <link preview>, <caption>` (plus `, replying to <author>: <quote>` for a quoted reply,
    /// then `, pinned` and the reactions).
    public var accessibilityLabel: String {
        var parts = attachments.map(\.label)
        if !text.isEmpty {
            parts.append(text)
        }
        if let linkPreview {
            parts.append(linkPreview.label)
        }
        let content = parts.joined(separator: ", ")
        var label = caption.isEmpty ? content : "\(content), \(caption)"
        if let senderName {
            label = "\(senderName): \(label)"
        }
        if let quoteAuthor {
            label += ", replying to \(quoteAuthor): \(quoteText ?? "")"
        }
        if let storyQuote {
            label += ", replying to \(storyQuote)"
        }
        if isPinned {
            label += ", pinned"
        }
        for pill in reactions {
            label += ", \(pill.accessibilityLabel)"
        }
        return label
    }
}

/// Which kind of call a missed-call row records (MSGR-8.8-IOS).
public enum MissedCallKind: Equatable, Sendable {
    case voice
    case video
}

/// The header as the screen draws it.
public struct ConversationHeaderContent: Equatable, Sendable {
    public let name: String
    public let initials: String
    /// Index into `MsgrColor.avatarTints`, the same as the conversation's chat-list row.
    public let tintIndex: Int
    public let isVerified: Bool
    /// "Disappears after 1 week" while a disappearing-message timer is set (MSGR-5.3-IOS); "" when it is Off.
    public let subtitle: String
    /// A group conversation (MSGR-6.3-IOS): the name block opens Group info instead of Verify safety number.
    public var isGroup = false
    /// The peer's decrypted profile picture (MSGR-2.15-IOS), drawn instead of the initials when it decodes; nil (the
    /// initials placeholder) when the peer has none or its key is not shared yet. MSGR-6.16-IOS: in a group, the group
    /// photo (nil while the group has none).
    public var peerAvatar: Data?
    /// What the contact profile shows beyond the name, check and picture (MSGR-18.2-IOS), from the same snapshot.
    public var contact = ContactProfileDetails()
    /// The peer allows screenshots (MSGR-33.7-IOS): the header and contact-profile tiles carry the warning dot.
    public var peerAllowsScreenshots = false
    /// MSGR-33.10-IOS: the other side's screenshot requirement applies (the peer's in a 1:1 chat, the group's flag in a
    /// group); the conversation locks while it holds and this device's Block screenshots is off.
    public var screenshotRequirementApplies = false

    /// What VoiceOver reads for the header's tile when it draws the picture. A group's reads "group photo", as Group
    /// info's hero does (MSGR-6.16-IOS).
    public var pictureLabel: String {
        isGroup ? "\(name), group photo" : "\(name), profile picture"
    }

    /// What VoiceOver reads for the header's tile when it draws the initials placeholder — also when stored bytes do
    /// not decode, so VoiceOver never announces a picture that is not on screen.
    public var placeholderLabel: String {
        isGroup ? "\(name), no group photo" : "\(name), no profile picture"
    }

    /// What VoiceOver reads for the header's tile given the stored picture alone: `pictureLabel` with bytes,
    /// `placeholderLabel` without. The tile picks between the two by what it actually decoded.
    public var avatarLabel: String {
        peerAvatar == nil ? placeholderLabel : pictureLabel
    }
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
    /// The system row an envelope that failed to decrypt is stored as (MSGR-4.7-IOS).
    public static let undecryptableText = "Undecryptable message"
    /// A missed call's system row (MSGR-8.8-IOS): "Missed voice call from Mara Okafor" / "Missed video call from …",
    /// named only by the conversation title ("Unknown" without one), never an aci or a number.
    public static func missedCallText(video: Bool, name: String) -> String {
        "Missed \(video ? "video" : "voice") call from \(name)"
    }

    /// A system row's line: its type's fixed text, or the stored body for an untyped one (a timer change).
    static func systemText(for message: ConversationMessage, peerName: String) -> String {
        switch message.systemType {
        case .unsupported: unsupportedText
        case .undecryptable: undecryptableText
        case .identityChanged: safetyNumberChangedText(name: peerName)
        case .droppedContent: droppedContentText
        case .missedVoiceCall: missedCallText(video: false, name: peerName)
        case .missedVideoCall: missedCallText(video: true, name: peerName)
        case .storyReaction:
            storyReactionText(emoji: message.body ?? "", name: peerName, outgoing: message.direction == .outgoing)
        case nil: message.body ?? ""
        }
    }

    /// A story reply's quote block (MSGR-23.6-IOS): "Story · <first line | Photo | Video>" on this account's reply;
    /// "Your story · <excerpt>" (just "Your story" when this device never held it) on a reply to this account's
    /// story, and "Story no longer available" once that story expired at `now`.
    static func storyQuote(_ story: StoryReplyPreview, outgoing: Bool, now: Int64?) -> String {
        if outgoing {
            return storyQuoteLine(prefix: storyPrefix, story.excerpt)
        }
        if let now, !story.isAvailable(at: now) {
            return storyUnavailableText
        }
        return storyQuoteLine(prefix: yourStoryPrefix, story.excerpt)
    }

    /// "<prefix> · <excerpt>", or the prefix alone without an excerpt.
    private static func storyQuoteLine(prefix: String, _ excerpt: StoryExcerpt?) -> String {
        let text: String? = switch excerpt {
        case let .text(line): line.isEmpty ? nil : line
        case .photo: "Photo"
        case .video: "Video"
        case nil: nil
        }
        return text.map { "\(prefix) · \($0)" } ?? prefix
    }

    public static let storyPrefix = "Story"
    public static let yourStoryPrefix = "Your story"
    public static let storyUnavailableText = "Story no longer available"

    /// A Story reaction row (MSGR-23.6-IOS): "<Name> reacted ❤️ to your story" (received) or "You reacted ❤️ to
    /// <Name>'s story" (sent), named only by the conversation title.
    public static func storyReactionText(emoji: String, name: String, outgoing: Bool) -> String {
        outgoing ? "You reacted \(emoji) to \(name)'s story" : "\(name) reacted \(emoji) to your story"
    }

    /// The missed call a system row records (MSGR-8.8-IOS), if it records one.
    static func missedCall(_ type: SystemMessageType?) -> MissedCallKind? {
        switch type {
        case .missedVoiceCall: .voice
        case .missedVideoCall: .video
        default: nil
        }
    }

    /// The button an Undecryptable row offers.
    public static let resetSecureSessionTitle = "Reset secure session"
    /// The composer's button while a changed safety number blocks sending (MSGR-2.7-IOS).
    public static let acceptSafetyNumberTitle = "Accept new safety number"
    /// Shown under that button when the accept could not be saved (MSGR-11.21-IOS): the Verify screen's own write
    /// failure copy, so both screens report the same failure the same way.
    public static let acceptSafetyNumberFailedText = SafetyNumberPresenter.writeFailedText
    /// What VoiceOver announces when an accept fails (MSGR-11.21-IOS): the failure text, only when `acceptFailed` turns
    /// on. VoiceOver does not read inserted text by itself. Each accept clears the flag first, so a repeat failure is
    /// announced again.
    public static func acceptFailedAnnouncement(previous: Bool, current: Bool) -> String? {
        current && !previous ? acceptSafetyNumberFailedText : nil
    }

    /// The header's way into the Verify screen, and the Verify screen's title.
    public static let verifySafetyNumberTitle = "Verify safety number"

    /// MSGR-31.10-IOS: the composer's Camera button (the app's camera, sending to this conversation only).
    public static let cameraLabel = "Camera"

    /// MSGR-32.3-IOS: the composer's hint while a hardware keyboard is attached in the conversation column.
    public static let returnToSendHint = "Return to send"

    public let calendar: Calendar
    public let locale: Locale
    public let tintCount: Int
    /// Built once: a Sendable value whose ICU formatter Foundation caches, so formatting a snapshot builds none.
    private let timeStyle: Date.FormatStyle

    public init(calendar: Calendar, locale: Locale, tintCount: Int = MsgrColor.avatarTints.count) {
        self.calendar = calendar
        self.locale = locale
        self.tintCount = max(tintCount, 1)
        timeStyle = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        )
    }

    public func header(for snapshot: ConversationSnapshot) -> ConversationHeaderContent {
        let name = Self.name(snapshot.title)
        return ConversationHeaderContent(
            name: name,
            initials: AvatarMonogram.initials(for: name),
            tintIndex: AvatarMonogram.tintIndex(for: snapshot.id, count: tintCount),
            isVerified: snapshot.isVerified,
            subtitle: DisappearingTimer.subtitle(seconds: snapshot.timerSeconds),
            isGroup: snapshot.isGroup,
            peerAvatar: snapshot.peerAvatar,
            contact: ContactProfileDetails(snapshot: snapshot),
            peerAllowsScreenshots: Self.peerAllowsScreenshots(snapshot),
            screenshotRequirementApplies: snapshot.screenshotRequirementApplies
        )
    }

    /// `now` (ms-epoch, MSGR-23.6-IOS) decides whether a reply's story has expired; nil treats every story as up.
    public func rows(for snapshot: ConversationSnapshot, now: Int64? = nil) -> [ConversationRow] {
        let peer = Self.name(snapshot.title)
        let pinned = Set(snapshot.pinnedMessageIDs)
        return snapshot.messages.map { message in
            var row = row(for: message, peerName: peer, now: now)
            row.isPinned = pinned.contains(message.id)
            return row
        }
    }

    public func row(for message: ConversationMessage, peerName: String, now: Int64? = nil) -> ConversationRow {
        if message.kind == .system {
            var row = ConversationRow(
                id: message.id,
                kind: .system,
                text: Self.systemText(for: message, peerName: peerName),
                caption: "",
                quoteAuthor: nil,
                quoteText: nil,
                action: message.systemType == .undecryptable ? .resetSecureSession : nil,
                isSafetyNumberChange: message.systemType == .identityChanged
            )
            row.missedCall = Self.missedCall(message.systemType)
            row.isStoryReaction = message.systemType == .storyReaction
            return row
        }
        let outgoing = message.direction == .outgoing
        let time = time(message.timestamp)
        let edited = message.editedAt != nil
        let body = message.body ?? ""
        var row = ConversationRow(
            id: message.id,
            kind: outgoing ? .outgoing : .incoming,
            text: body,
            enlargedEmojiCount: message.attachments.isEmpty ? Self.enlargedEmojiCount(in: body) : nil,
            caption: outgoing ? Self.statusLine(time: time, status: message.status, edited: edited)
                : Self.editedCaption(time, edited: edited),
            quoteAuthor: message.quote.map { Self.quoteAuthor($0.author, peerName: peerName) },
            quoteText: message.quote.map { $0.text ?? "" },
            action: nil,
            isSafetyNumberChange: false,
            attachments: message.attachments.map { attachment($0, outgoing: outgoing, expiresAt: message.expiresAt) }
        )
        row.timestamp = message.timestamp
        row.isEdited = edited
        row.reactions = message.reactions.map {
            ReactionPill(emoji: $0.emoji, count: $0.count, isMine: $0.includesMine)
        }
        row.senderName = outgoing ? nil : message.senderName
        row.linkPreview = message.linkPreview.flatMap { preview in
            guard LinkPreviewRules.previewURLMatchesBody(url: preview.url, body: body) else { return nil }
            return Self.linkPreviewCard(preview)
        }
        row.storyQuote = message.story.map { Self.storyQuote($0, outgoing: outgoing, now: now) }
        return row
    }

    /// The presentation shared by provisional sends and stored text rows.
    static func enlargedEmojiCount(in body: String) -> Int? {
        var count = 0
        // Two emoji can have any amount of whitespace between them. A fixed scan limit could miss
        // a letter anywhere in that gap, which would make the whole body regular text.
        for character in body where !character.unicodeScalars.allSatisfy(\.properties.isWhitespace) {
            guard count < 2, EmojiGrapheme.isEmoji(character) else { return nil }
            count += 1
        }
        return count == 0 ? nil : count
    }

    /// "<time>" while pending, then "<time> · Sent", "· Delivered", "· Read"; prefixed "Edited · " once the body was
    /// edited (MSGR-5.7-IOS: "Edited · 14:02 · Read").
    public static func statusLine(time: String, status: MessageStatus?, edited: Bool = false) -> String {
        let line = switch status {
        case nil: time
        case .sent: "\(time) · Sent"
        case .delivered: "\(time) · Delivered"
        case .read: "\(time) · Read"
        }
        return editedCaption(line, edited: edited)
    }

    /// "You", the peer's name, or "Unknown" for a quote whose author is neither.
    static func quoteAuthor(_ author: QuoteAuthor, peerName: String) -> String {
        switch author {
        case .me: selfName
        case .peer: peerName
        case .unknown: unknownName
        }
    }

    /// The system row a peer's identity-key change is stored as, and the blocked composer's banner (MSGR-2.7-IOS):
    /// "Your safety number with Mara Okafor has changed".
    public static func safetyNumberChangedText(name: String) -> String {
        "Your safety number with \(name) has changed"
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

    /// The locale's short time (12- or 24-hour) in the presenter's calendar and time zone.
    public func time(_ milliseconds: Int64) -> String {
        timeStyle.format(Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000))
    }
}

public extension ConversationPresenter {
    /// What VoiceOver announces for the typing row (MSGR-4.17-IOS): its copy, only when the row APPEARS (`previous`
    /// nil, `current` set). VoiceOver does not read inserted text by itself; a refresh of a row already shown and its
    /// disappearance announce nothing.
    static func typingAnnouncement(previous: String?, current: String?) -> String? {
        previous == nil ? current : nil
    }
}
