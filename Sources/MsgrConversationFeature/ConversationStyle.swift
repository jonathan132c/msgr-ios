import MsgrDesign
import SwiftUI

/// Every visual value the conversation screen draws with, by semantic role, each mapped to a MsgrDesign token
/// (design/msgr/Conversation.dc.html). Views read colors, faces and sizes ONLY through here, so a design-system swap is
/// a change to this one file (or to Tokens.swift), and `ConversationStyleTests` pins the values the acceptance
/// criteria name. No literal color or size is spelled here.
///
/// Deliberate deviations from the artboard, following the ticket:
/// - the header avatar is 36 pt (the artboard draws 40) and takes the conversation's chat-list tint
///   (`AvatarMonogram.tintIndex`), so a chat looks the same in the list and in the header;
/// - the trailing composer button is Record voice message (inert until MSGR-5.5-IOS) while the draft is empty and
///   Send once there is text — the artboard shows only the empty state;
/// - a muted "Message not sent." line under the list when the last send threw (the artboard has no failure state;
///   a per-row failed status and retry need a storage status and are a follow-up);
/// - a quote bar above the composer shows the reply being written (swipe-to-quote needs one; the artboard has none);
/// - elements owned by other tickets are not rendered: the voice note and the view-once photo. The pinned bar, the
///   reaction pill and the "Edited ·" prefix are MSGR-5.7-IOS's;
/// - the header carries a 44 pt Disappearing messages (timer) button before Video call (MSGR-5.3-IOS): the artboard
///   links the timer subtitle instead, but that line is under 44 pt and absent while the timer is Off;
/// - MSGR-5.7-IOS: the message-request "sheet" is a bottom panel in the composer's place (so the messages stay
///   readable above it), and the header gains a More menu holding Block for accepted chats.
enum ConversationStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let minHitTarget = MsgrMetric.minHitTarget
    static let iconSize = MsgrMetric.iconSize

    // MARK: Header

    static let headerHeight = MsgrMetric.conversationHeaderHeight
    static let headerInset = MsgrMetric.conversationHeaderInset
    static let headerGap = MsgrMetric.conversationHeaderGap
    static let headerForeground = MsgrColor.text
    static let avatarSize = MsgrMetric.conversationAvatarSize
    static let avatarCornerRadius = MsgrMetric.conversationAvatarCornerRadius
    static let avatarTextSize = MsgrMetric.conversationAvatarTextSize
    static let nameSize = MsgrMetric.rowNameSize
    static let titleGap = MsgrMetric.conversationTitleGap
    static let titleLineGap = MsgrMetric.conversationTitleLineGap
    static let verified = MsgrColor.accent
    static let verifiedIconSize = MsgrMetric.verifiedIconSize
    static let subtitle = MsgrColor.muted
    static let subtitleSize = MsgrMetric.captionSize
    static let subtitleIconSize = MsgrMetric.subtitleIconSize
    static let subtitleIconGap = MsgrMetric.subtitleIconGap

    // MARK: Message list

    static let messageSpacing = MsgrMetric.messageSpacing
    static let listHorizontalPadding = MsgrMetric.messageListHorizontalPadding
    static let listTopPadding = MsgrMetric.messageListTopPadding
    static let listBottomPadding = MsgrMetric.messageListBottomPadding
    static let bubbleMaxWidth = MsgrMetric.bubbleMaxWidth
    static let bubbleCornerRadius = MsgrMetric.bubbleCornerRadius
    static let bubbleTailRadius = MsgrMetric.bubbleTailRadius
    static let bodySize = MsgrMetric.bodySize
    static let statusSize = MsgrMetric.statusSize

    // Incoming: left, `surface2`, the time beneath at the trailing edge.
    static let incomingFill = MsgrColor.surface2
    static let incomingText = MsgrColor.text
    static let incomingTime = MsgrColor.muted
    static let incomingVerticalPadding = MsgrMetric.incomingBubbleVerticalPadding
    static let incomingHorizontalPadding = MsgrMetric.incomingBubbleHorizontalPadding
    static let incomingSpacing = MsgrMetric.incomingBubbleSpacing

    // Outgoing: right, `accent` with `onAccent` text, the status line in `onAccentMuted`.
    static let outgoingFill = MsgrColor.accent
    static let outgoingText = MsgrColor.onAccent
    static let outgoingStatus = MsgrColor.onAccentMuted
    static let outgoingPadding = MsgrMetric.outgoingBubblePadding
    static let outgoingBottomPadding = MsgrMetric.outgoingBubbleBottomPadding
    static let outgoingTextInset = MsgrMetric.outgoingTextInset
    static let outgoingSpacing = MsgrMetric.outgoingBubbleSpacing

    // The quoted-reply block inside a bubble (and the quote bar above the composer).
    static let quoteOnAccentFill = MsgrColor.quoteOnAccent
    static let quoteOnSurfaceFill = MsgrColor.surface
    static let quoteCornerRadius = MsgrMetric.quoteCornerRadius
    static let quoteVerticalPadding = MsgrMetric.quoteVerticalPadding
    static let quoteHorizontalPadding = MsgrMetric.quoteHorizontalPadding
    static let quoteSpacing = MsgrMetric.quoteSpacing
    static let quoteSize = MsgrMetric.captionSize

    // System and typing rows: muted 13 pt; system rows centred with the timer glyph.
    static let systemText = MsgrColor.muted
    static let systemSize = MsgrMetric.captionSize
    static let systemIconSize = MsgrMetric.subtitleIconSize
    static let systemIconGap = MsgrMetric.systemRowIconGap
    static let typingText = MsgrColor.muted
    // The Reset secure session button an Undecryptable system row offers: accent text, at least 44 pt tall.
    static let systemActionText = MsgrColor.accent
    static let systemActionHeight = MsgrMetric.minHitTarget
    static let systemActionSpacing = MsgrMetric.quoteSpacing

    /// How far a bubble must be dragged right before it becomes the quote.
    static let swipeToQuoteDistance = MsgrMetric.minHitTarget

    // MARK: Composer

    static let composerTopPadding = MsgrMetric.composerTopPadding
    static let composerHorizontalPadding = MsgrMetric.composerHorizontalPadding
    static let composerBottomPadding = MsgrMetric.composerBottomPadding
    static let composerGap = MsgrMetric.composerGap
    static let composerCornerRadius = MsgrMetric.composerCornerRadius
    static let composerFieldPadding = MsgrMetric.composerFieldPadding
    static let attachmentFill = MsgrColor.surface
    static let attachmentForeground = MsgrColor.text
    static let fieldFill = MsgrColor.surface
    static let fieldText = MsgrColor.text
    static let placeholder = MsgrColor.muted
    static let sendFill = MsgrColor.accent
    static let sendForeground = MsgrColor.onAccent
    /// The Send / Record voice message button: 44 pt square.
    static let sendButtonSize = MsgrMetric.minHitTarget

    // MARK: Safety number changed (MSGR-2.7-IOS)

    /// The banner that replaces the composer while a changed safety number blocks sending: `surface2` with `warn`
    /// text, and the accent "Accept new safety number" button (`sendFill`, at least 44 pt).
    static let sendBlockedFill = MsgrColor.surface2
    static let sendBlockedText = MsgrColor.warn
    static let sendBlockedMinHeight = MsgrMetric.sendBlockedBannerMinHeight
    static let sendBlockedCornerRadius = MsgrMetric.safetyNumberBannerCornerRadius
    static let sendBlockedPadding = MsgrMetric.safetyNumberBannerPadding

    // MARK: Reactions, pins, requests (MSGR-5.7-IOS)

    /// The reaction pill under a bubble: `surface2` with a `border` hairline; this user's own reaction is outlined in
    /// `accent` instead.
    static let reactionFill = MsgrColor.surface2
    static let reactionBorder = MsgrColor.border
    static let reactionMineBorder = MsgrColor.accent
    static let reactionText = MsgrColor.text
    static let reactionBorderWidth = MsgrMetric.hairline
    static let reactionCornerRadius = MsgrMetric.chipCornerRadius
    static let reactionHorizontalPadding = MsgrMetric.badgePadding
    static let reactionVerticalPadding = MsgrMetric.quoteSpacing
    static let reactionSpacing = MsgrMetric.quoteSpacing
    /// How far the pill row overlaps the bubble's bottom edge, as the artboard draws it.
    static let reactionRowSpacing = MsgrMetric.quoteSpacing
    /// The More sheet's emoji buttons: at least 44 pt.
    static let reactionPickerCell = MsgrMetric.minHitTarget

    /// The pinned banner at the top of the list: `surface` with `text`, the counter `muted`, at least 44 pt tall.
    static let pinnedFill = MsgrColor.surface
    static let pinnedText = MsgrColor.text
    static let pinnedCounter = MsgrColor.muted
    static let pinnedIcon = MsgrColor.accent
    static let pinnedHeight = MsgrMetric.minHitTarget
    static let pinnedHorizontalPadding = MsgrMetric.quoteHorizontalPadding
    static let pinnedCornerRadius = MsgrMetric.quoteCornerRadius

    /// The request panel (Accept / Block / Report) and the blocked line, in the composer's place: `surface2`, the
    /// accent Accept, `warn` Block / Report text.
    static let requestFill = MsgrColor.surface2
    static let requestText = MsgrColor.text
    static let requestMuted = MsgrColor.muted
    static let requestDestructive = MsgrColor.warn
    static let requestCornerRadius = MsgrMetric.safetyNumberBannerCornerRadius
    static let requestPadding = MsgrMetric.safetyNumberBannerPadding
    static let requestButtonFill = MsgrColor.surface

    // MARK: Type

    static func tint(index: Int) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[((index % tints.count) + tints.count) % tints.count]
    }

    /// Message bodies (Hanken 400, 15 pt).
    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: bodySize)
    }

    /// The header name (Hanken 600, 16 pt).
    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: nameSize)
    }

    /// The avatar initials (Hanken 600, 14 pt).
    static var avatarFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: avatarTextSize)
    }

    /// Subtitle, system and typing rows (Hanken 400, 13 pt).
    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: systemSize)
    }

    /// Bubble times and status lines (Hanken 400, 12 pt).
    static var statusFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: statusSize)
    }

    /// A quote's text (Hanken 400, 13 pt).
    static var quoteFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: quoteSize)
    }

    /// A system row's action button (Hanken 600, 13 pt).
    static var systemActionFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: systemSize)
    }

    /// A reaction pill's emoji and count (Hanken 400, 12 pt).
    static var reactionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: statusSize)
    }

    /// A quote's author (Hanken 600, 13 pt).
    static var quoteAuthorFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: quoteSize)
    }
}
