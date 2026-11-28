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
/// - the trailing composer button is Record voice message (hold to record, slide up to lock; MSGR-5.5-IOS) while the
///   draft is empty and Send once there is text — the artboard shows only the empty state;
/// - a muted "Message not sent." line under the list when the last send threw (the artboard has no failure state;
///   a per-row failed status and retry need a storage status and are a follow-up);
/// - a quote bar above the composer shows the reply being written (swipe-to-quote needs one; the artboard has none);
/// - the voice note and the view-once photo (MSGR-5.5-IOS) draw as the artboard does; a photo thumbnail, a file row,
///   the attachment preview sheet and the recording strip have no artboard and reuse the bubble and composer tokens;
/// - the pinned bar, the reaction pill and the "Edited ·" prefix are MSGR-5.7-IOS's;
/// - the header carries a 44 pt Disappearing messages (timer) button before Video call (MSGR-5.3-IOS): the artboard
///   links the timer subtitle instead, but that line is under 44 pt and absent while the timer is Off;
/// - MSGR-5.7-IOS: the message-request "sheet" is a bottom panel in the composer's place (so the messages stay
///   readable above it), and the header gains a More menu holding Block for accepted chats;
/// - MSGR-5.11-IOS: web links in a body have no artboard; they keep the body face and are underlined, `accent` in an
///   incoming bubble and `onAccent` in an outgoing one;
/// - MSGR-4.14-IOS: two adjacent bubbles sit `bubbleGap` (3 pt) apart, whatever their content (text, photo, file,
///   voice, view-once), instead of the artboard's 10 pt; system rows, the one-line notices, the typing line and the
///   bottom sentinel keep `messageSpacing` (10 pt) from what precedes them (`topGaps(rows:)`, `trailingGaps`);
/// - MSGR-4.17-IOS: the typing row's dots sit on the text's last baseline (SwiftUI's real baseline alignment), where
///   the artboard approximates it with a 4 px bottom padding; its fixed 18 px row height is not copied, so Dynamic
///   Type can grow the row;
/// - MSGR-21.5-IOS: design/msgr/MessageMotion.dc.html names the "New messages" pill in prose but does not draw it,
///   so its shape is derived here from the composer's Send button (`accent` fill, `onAccent` ink, 44 pt), as a
///   capsule (its radius follows the height, so no size is spelled) centred above the composer.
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

    /// The gap between a row and deliberate structure next to it: a system row, a notice, the typing line.
    static let messageSpacing = MsgrMetric.messageSpacing
    /// The gap between two adjacent bubbles (MSGR-4.14-IOS).
    static let bubbleGap = MsgrMetric.bubbleGap
    static let listHorizontalPadding = MsgrMetric.messageListHorizontalPadding
    static let listTopPadding = MsgrMetric.messageListTopPadding
    static let listBottomPadding = MsgrMetric.messageListBottomPadding
    /// How close to the end of the list still counts as reading the newest message, so a keyboard or composer resize
    /// re-pins the last bubble above the composer (MSGR-4.12-IOS, `ConversationScrollState`): one 44 pt hit target.
    static let scrollBottomTolerance = MsgrMetric.minHitTarget
    static let bubbleMaxWidth = MsgrMetric.bubbleMaxWidth
    static let bubbleCornerRadius = MsgrMetric.bubbleCornerRadius
    static let bubbleTailRadius = MsgrMetric.bubbleTailRadius
    static let bodySize = MsgrMetric.bodySize
    static let statusSize = MsgrMetric.statusSize

    // Incoming: left, `surface2`, the time beneath at the trailing edge.
    static let incomingFill = MsgrColor.surface2
    static let incomingText = MsgrColor.text
    static let incomingTime = MsgrColor.muted
    /// The sender's name above an incoming bubble in a group (MSGR-6.3-IOS): accent, like the Edit and badge accents.
    static let senderName = MsgrColor.accent
    static let incomingVerticalPadding = MsgrMetric.incomingBubbleVerticalPadding
    static let incomingHorizontalPadding = MsgrMetric.incomingBubbleHorizontalPadding
    static let incomingSpacing = MsgrMetric.incomingBubbleSpacing

    // Outgoing: right, the accent fade (MSGR-27.7-IOS) with `onAccent` text, the status line in `onAccentMuted`.
    static let outgoingFill = MsgrColor.accentFade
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
    /// MSGR-4.17-IOS: the shimmer's highlight sweeping across the muted typing text (`.typing-text`'s `#EEF1EC` stop).
    static let typingHighlight = MsgrColor.text
    /// The shimmer gradient's stops, as shares of its width (`#9BA7A6 35%, #EEF1EC 50%, #9BA7A6 65%`): a highlight
    /// band 30 % of the gradient wide. Unitless, like `imageMinZoom`, so no MsgrDesign token.
    static let typingHighlightStart: CGFloat = 0.35
    static let typingHighlightPeak: CGFloat = 0.5
    static let typingHighlightEnd: CGFloat = 0.65
    /// The three dots: `typingText`'s muted colour, 4 pt, 3 pt apart, rising 4 pt (`.typing-dot`).
    static let typingDot = MsgrColor.muted
    static let typingDotSize = MsgrMetric.typingDotSize
    static let typingDotGap = MsgrMetric.typingDotGap
    static let typingDotLeadingInset = MsgrMetric.typingDotLeadingInset
    static let typingDotRise = MsgrMetric.typingDotRise
    // The Reset secure session button an Undecryptable system row offers: accent text, at least 44 pt tall.
    static let systemActionText = MsgrColor.accent
    static let systemActionHeight = MsgrMetric.minHitTarget
    static let systemActionSpacing = MsgrMetric.quoteSpacing

    /// A web link in an incoming bubble's body (MSGR-5.11-IOS; `surface2`): the body's face, underlined, in `accent`
    /// like the other accents on that surface.
    static let incomingLink = MsgrColor.accent
    /// A link in an outgoing bubble (the fade): an accent link would vanish, so `onAccent` like the body — the
    /// underline is what marks it.
    static let outgoingLink = MsgrColor.onAccent
    /// Every link is underlined, so it reads as a link whatever its colour.
    static let linkUnderline = Text.LineStyle.single

    /// The link colour for the bubble a body sits in.
    static func linkColor(outgoing: Bool) -> Color {
        outgoing ? outgoingLink : incomingLink
    }

    /// How far a bubble must be dragged right before it becomes the quote.
    static let swipeToQuoteDistance = MsgrMetric.minHitTarget

    /// MSGR-21.5-IOS: the "N new messages" pill over the list while reading history — the accent fade (MSGR-27.7-IOS)
    /// with `onAccent` ink, 44 pt tall, a capsule, `messageSpacing` above the composer.
    static let newMessagesFill = MsgrColor.accentFade
    static let newMessagesText = MsgrColor.onAccent
    static let newMessagesHeight = MsgrMetric.minHitTarget
    static let newMessagesHorizontalPadding = MsgrMetric.composerFieldPadding
    static let newMessagesBottomPadding = MsgrMetric.messageSpacing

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
    /// MSGR-27.7-IOS: Send, Record voice message and the accent actions are filled with the accent fade.
    static let sendFill = MsgrColor.accentFade
    static let sendForeground = MsgrColor.onAccent
    /// The composer caret's flat accent, never a fill; View once is the shared fade switch (MSGR-27.7-IOS).
    static let accentTint = MsgrColor.accent
    static let switchStyle = MsgrAccentSwitchStyle()
    /// The Send / Record voice message button: 44 pt square.
    static let sendButtonSize = MsgrMetric.minHitTarget

    // MARK: Attachments (MSGR-5.5-IOS)

    /// The voice note's play button: 44 pt, radius 15, the accent fade (MSGR-27.7-IOS) with an `onAccent` glyph.
    static let voicePlaySize = MsgrMetric.voicePlayButtonSize
    static let voicePlayCornerRadius = MsgrMetric.voicePlayButtonCornerRadius
    static let voicePlayFill = MsgrColor.accentFade
    static let voicePlayGlyph = MsgrColor.onAccent
    /// The waveform: 24 bars, 3 pt wide with 3 pt gaps, radius 2, at most 28 pt; played bars the accent fade
    /// (MSGR-27.7-IOS: up to 28 pt tall, so not a ≤ 4 pt bar that may stay flat), unplayed `waveformRest` (#4A565B).
    static let waveformBarWidth = MsgrMetric.waveformBarWidth
    static let waveformBarGap = MsgrMetric.waveformBarGap
    static let waveformBarCornerRadius = MsgrMetric.waveformBarCornerRadius
    static let waveformMaxHeight = MsgrMetric.waveformMaxHeight
    static let waveformMinHeight = MsgrMetric.waveformMinHeight
    static let waveformPlayed = MsgrColor.accentFade
    static let waveformRest = MsgrColor.waveformRest
    /// Inside an outgoing bubble (`outgoingFill`, the fade) the accent tile and bars would vanish: the tile is
    /// `onAccent` with an `accent1` glyph (MSGR-27.7-IOS: the light theme's deep `accent` does not read on the navy
    /// tile; the fade's light start tone does in both themes), played bars `onAccent`, unplayed `onAccentMuted`.
    static let voicePlayFillOutgoing = MsgrColor.onAccent
    static let voicePlayGlyphOutgoing = MsgrColor.accent1
    static let waveformPlayedOutgoing = MsgrColor.onAccent
    static let waveformRestOutgoing = MsgrColor.onAccentMuted
    static let voiceRowGap = MsgrMetric.voiceRowGap
    /// The chip ("0:42 · 1x"): `muted`, 13 pt, at least 44 pt tall to tap.
    static let voiceChipText = MsgrColor.muted
    static let voiceChipSize = MsgrMetric.voiceChipSize

    /// The voice row's colours for the bubble it sits in.
    struct VoicePalette: Equatable {
        /// The tile and the played bars: the fade on an incoming bubble, flat `onAccent` on an outgoing one.
        let playFill: MsgrAccentFill
        let playGlyph: Color
        let played: MsgrAccentFill
        let rest: Color
    }

    /// Incoming bubbles (`surface2`) keep the artboard's accent-fade tile and bars; outgoing ones (the fade) switch to
    /// the on-accent variants so the tile and the waveform stay visible.
    static func voicePalette(outgoing: Bool) -> VoicePalette {
        outgoing
            ? VoicePalette(
                playFill: .flat(voicePlayFillOutgoing),
                playGlyph: voicePlayGlyphOutgoing,
                played: .flat(waveformPlayedOutgoing),
                rest: waveformRestOutgoing
            )
            : VoicePalette(
                playFill: .fade(voicePlayFill),
                playGlyph: voicePlayGlyph,
                played: .fade(waveformPlayed),
                rest: waveformRest
            )
    }

    /// The view-once bubble: 48 pt tall, a dashed `accent` border, `accent` text.
    static let viewOnceHeight = MsgrMetric.viewOnceBubbleHeight
    static let viewOnceBorder = MsgrColor.accent
    static let viewOnceBorderWidth = MsgrMetric.viewOnceBorderWidth
    static let viewOnceDash = MsgrMetric.dashLength
    static let viewOnceText = MsgrColor.accent
    /// The full-screen view-once viewer's backdrop (and the image viewer's, MSGR-5.9-IOS).
    static let viewerBackground = MsgrColor.background
    /// The image viewer's zoom range and double-tap zoom (MSGR-5.9-IOS): unitless scale factors, not sizes, so they
    /// have no MsgrDesign token. 1 is the photo fitted to the screen.
    static let imageMinZoom: CGFloat = 1
    static let imageMaxZoom: CGFloat = 4
    static let imageDoubleTapZoom: CGFloat = 2.5
    static let attachmentImageMaxHeight = MsgrMetric.attachmentImageMaxHeight
    static let fileIconSize = MsgrMetric.fileIconSize
    /// The muted notice line ("This file is too large", the rate-limit line).
    static let noticeText = MsgrColor.muted
    /// The recording strip's live dot.
    static let recordingIndicator = MsgrColor.warn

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
    /// The gap between the bubble and the reaction pills under it.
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

    /// A group bubble's sender name (Hanken 600, 13 pt; MSGR-6.3-IOS).
    static var senderNameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: quoteSize)
    }

    /// The voice chip (Hanken 500, 13 pt).
    static var voiceChipFont: Font {
        MsgrFont.scaled(MsgrFont.bodyMedium, size: voiceChipSize)
    }

    /// The new-messages pill's copy (Hanken 600, 15 pt; MSGR-21.5-IOS).
    static var newMessagesFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: bodySize)
    }

    /// A quote's author (Hanken 600, 13 pt).
    static var quoteAuthorFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: quoteSize)
    }
}

// MARK: - Message list gaps (MSGR-4.14-IOS)

extension ConversationStyle {
    /// The space above each row of the message list, by row id: none above the first row, `bubbleGap` between two
    /// bubbles (incoming or outgoing, of any content: text, photo, file, voice, view-once), `messageSpacing` where
    /// either neighbour is a system row. Keyed only on `ConversationRow.Kind`, so no content kind can keep another gap.
    static func topGaps(rows: [ConversationRow]) -> [ConversationRow.ID: CGFloat] {
        var gaps: [ConversationRow.ID: CGFloat] = [:]
        var previous: ConversationRow.Kind?
        for row in rows {
            gaps[row.id] = previous.map { gap(between: $0, and: row.kind) } ?? 0
            previous = row.kind
        }
        return gaps
    }

    /// The gap between two adjacent rows of these kinds.
    static func gap(between upper: ConversationRow.Kind, and lower: ConversationRow.Kind) -> CGFloat {
        upper == .system || lower == .system ? messageSpacing : bubbleGap
    }

    /// The space above each element that may follow the rows (the notices, the typing line, then the bottom sentinel),
    /// in order: `messageSpacing` once a row or an earlier present element precedes it, 0 for the first element of an
    /// otherwise empty list — exactly the gaps the list's former uniform `messageSpacing` gave them.
    static func trailingGaps(hasRows: Bool, present: [Bool]) -> [CGFloat] {
        var preceded = hasRows
        return present.map { isPresent in
            let gap = preceded ? messageSpacing : 0
            preceded = preceded || isPresent
            return gap
        }
    }
}
