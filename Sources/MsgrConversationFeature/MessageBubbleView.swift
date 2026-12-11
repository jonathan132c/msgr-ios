import MsgrDesign
import SwiftUI

/// One row of the message list (design/msgr/Conversation.dc.html): an incoming bubble (left, `surface2`, the time
/// beneath), an outgoing bubble (right, the accent fade, an optional quote block above the body and the status line
/// below), or a centred, muted system line. Dragging a bubble right past `swipeToQuoteDistance` quotes it (`onQuote`);
/// VoiceOver gets the same as a Reply action. An attachment message (MSGR-5.5-IOS) draws its files above the caption
/// (`AttachmentContentView`); a view-once photo draws as the dashed `ViewOnceBubble` instead of a bubble.
///
/// MSGR-5.7-IOS: a long press opens the context menu (`MessageContextMenu`: the six-emoji quick row, More, Reply, Edit
/// for own messages under 24 h, Pin / Unpin, Copy, Delete for me), and the reactions draw as pills under the bubble —
/// a view-once row's too (MSGR-11.32-IOS).
///
/// MSGR-5.11-IOS: http(s) links in the body are underlined, tappable spans (`MessageLinks`); Copy still copies the
/// original body, and the long-press menu and swipe-to-quote work on a linked bubble as on any other.
///
/// MSGR-5.13-IOS: a text with a link-preview card draws it under the body (`MessageLinkPreviewView`), from the stored
/// preview only; a tap on the card opens its persisted url like a link tap.
///
/// MSGR-5.22-IOS: a text-only body of one or two emoji doubles in size and draws directly on the conversation
/// surface. Its time, delivery state and any quote use the ink for that surface, including during the entrance.
struct MessageBubbleView: View {
    let row: ConversationRow
    let model: ConversationModel
    let onQuote: () -> Void
    /// Reset secure session, for a system row whose `action` offers it.
    var onResetSession: () -> Void = {}
    /// The context menu's actions; nil offers no menu (a system row, or a chat that is a request or blocked).
    var menu: MessageMenuActions?

    @State private var dragOffset: CGFloat = 0
    /// MSGR-21.2-IOS: the body's links, scanned once per text, not once per entrance frame.
    @State private var linkMemo = MessageLinkMemo()
    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.conversationChrome) private var chrome // MSGR-32.12-IOS: the 460 pt column / 280 pt screen cap
    /// MSGR-21.2-IOS: while a sent bubble lifts out of the composer, the fill, body ink and corners it cross-fades
    /// through (`MessageEntranceModifier`); nil at rest.
    @Environment(\.messageEntranceLook) private var entranceLook

    var body: some View {
        if let viewOnce = row.attachments.first(where: \.isViewOnce), row.kind != .system {
            VStack(
                alignment: row.kind == .outgoing ? .trailing : .leading,
                spacing: ConversationStyle.incomingSpacing
            ) {
                // MSGR-11.32-IOS: a view-once row gets the same long-press menu and reaction pills as any bubble.
                withMenu(
                    ViewOnceBubble(messageID: row.id, content: viewOnce, outgoing: row.kind == .outgoing, model: model)
                )
                Text(row.caption)
                    .font(ConversationStyle.statusFont)
                    .foregroundStyle(ConversationStyle.incomingTime)
                    .chatBackgroundCaptionSurface(when: model.chatBackground != nil)
                    .frame(maxWidth: .infinity, alignment: row.kind == .outgoing ? .trailing : .leading)
                    .accessibilityIdentifier("message-time-\(row.id)")
                if !row.reactions.isEmpty {
                    ReactionPillRow(rowID: row.id, pills: row.reactions)
                }
            }
        } else {
            content
        }
    }

    /// `view` with the long-press menu when `menu` offers one; shared by bubbles and view-once rows.
    @ViewBuilder
    private func withMenu(_ view: some View) -> some View {
        if let menu {
            view.msgrPressContextMenu { MessageContextMenu(row: row, actions: menu) }
        } else {
            view
        }
    }

    @ViewBuilder
    private var content: some View {
        switch row.kind {
        case .system:
            systemRow
        case .incoming:
            HStack(spacing: 0) {
                bubbleWithReactions(alignment: .leading)
                Spacer(minLength: 0)
            }
        case .outgoing:
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                bubbleWithReactions(alignment: .trailing)
            }
        }
    }

    private func bubbleWithReactions(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: ConversationStyle.reactionRowSpacing) {
            withMenu(bubble)
            if !row.reactions.isEmpty {
                ReactionPillRow(rowID: row.id, pills: row.reactions)
            }
        }
    }

    /// The system line's glyph: a warning lock on an Undecryptable row, a shield on a safety-number change
    /// (MSGR-2.7-IOS), the timer otherwise.
    static func systemGlyph(for row: ConversationRow) -> String {
        if row.action == .resetSecureSession {
            return "lock.trianglebadge.exclamationmark"
        }
        // MSGR-8.8-IOS: a missed call reads with its media kind's glyph.
        switch row.missedCall {
        case .voice: return "phone.arrow.down.left"
        case .video: return "video"
        case nil: break
        }
        // MSGR-23.6-IOS: a story reaction reads as a reaction, never as a timer change.
        if row.isStoryReaction {
            return "face.smiling"
        }
        return row.isSafetyNumberChange ? "checkmark.shield" : "timer"
    }

    private var bubble: some View {
        let outgoing = row.kind == .outgoing
        let shape = shape(outgoing)
        let enlarged = row.enlargedEmojiCount != nil
        let onAccent = outgoing && !enlarged
        let bodyInk = onAccent ? entranceLook?.ink ?? ConversationStyle.outgoingText : ConversationStyle.incomingText
        return BubbleStack(spacing: outgoing ? ConversationStyle.outgoingSpacing : ConversationStyle.incomingSpacing) {
            if let sender = row.senderName {
                // MSGR-6.3-IOS: who wrote an incoming group message.
                Text(sender)
                    .font(ConversationStyle.senderNameFont)
                    .foregroundStyle(ConversationStyle.senderName)
                    .accessibilityIdentifier("message-sender-\(row.id)")
            }
            if let author = row.quoteAuthor {
                quoteBlock(author: author, text: row.quoteText ?? "", onAccent: onAccent)
                    .layoutValue(key: BubblePart.self, value: .fillsWidth)
            }
            if let story = row.storyQuote {
                // MSGR-23.6-IOS: the story this text privately replies to, on the quote block's own tokens.
                StoryReplyQuoteView(
                    messageID: row.id,
                    text: story,
                    ink: bodyInk,
                    fill: onAccent ? entranceLook?.quoteFill ?? ConversationStyle.quoteOnAccentFill
                        : ConversationStyle.quoteOnSurfaceFill
                )
                .layoutValue(key: BubblePart.self, value: .fillsWidth)
            }
            ForEach(row.attachments, id: \.position) { attachment in
                AttachmentContentView(messageID: row.id, content: attachment, outgoing: outgoing, model: model)
            }
            if !row.text.isEmpty || row.attachments.isEmpty {
                // MSGR-5.11-IOS: http(s) links are tappable spans (each its own accessibility link); the characters
                // are the body's own, and only a tap opens one (ConversationView's open handler).
                // MSGR-21.2-IOS: a sent bubble's link spans follow the entrance ink too (a span's own colour wins
                // over `foregroundStyle`, so on the field's fill the accent-bubble link colour would not read).
                let linkColor = (onAccent ? entranceLook?.ink : nil) ?? ConversationStyle.linkColor(outgoing: onAccent)
                Text(MessageLinks.attributedBody(row.text, links: linkMemo.links(in: row.text), linkColor: linkColor))
                    .font(enlarged ? ConversationStyle.emojiBodyFont : ConversationStyle.bodyFont)
                    .foregroundStyle(bodyInk)
                    .tint(linkColor)
                    .accessibilityActions { linkActions }
                    .padding(.horizontal, outgoing ? ConversationStyle.outgoingTextInset : 0)
                    .accessibilityIdentifier("message-body-\(row.id)")
            }
            if let card = row.linkPreview {
                // MSGR-5.13-IOS: the persisted card, under the untouched body.
                MessageLinkPreviewView(messageID: row.id, card: card, outgoing: outgoing, model: model)
                    .layoutValue(key: BubblePart.self, value: .fillsWidth)
            }
            Text(row.caption)
                .font(ConversationStyle.statusFont)
                .foregroundStyle(
                    onAccent ? entranceLook?.statusInk ?? ConversationStyle.outgoingStatus
                        : ConversationStyle.incomingTime
                )
                .padding(.horizontal, outgoing ? ConversationStyle.outgoingTextInset : 0)
                .layoutValue(key: BubblePart.self, value: .trailing)
                .accessibilityIdentifier(outgoing ? "message-status-\(row.id)" : "message-time-\(row.id)")
        }
        .padding(.top, outgoing ? ConversationStyle.outgoingPadding : ConversationStyle.incomingVerticalPadding)
        .padding(
            .bottom,
            outgoing ? ConversationStyle.outgoingBottomPadding : ConversationStyle.incomingVerticalPadding
        )
        .padding(
            .horizontal,
            outgoing ? ConversationStyle.outgoingPadding : ConversationStyle.incomingHorizontalPadding
        )
        .background {
            if !enlarged {
                shape.fill(ConversationStyle.bubbleFill(outgoing: outgoing, entrance: entranceLook))
            } else if model.chatBackground != nil {
                shape.fill(ConversationStyle.screenBackground)
            }
        }
        .chatBackgroundBubbleShape(shape)
        .frame(
            maxWidth: ConversationStyle.bubbleMaxWidth(for: chrome.layout),
            alignment: outgoing ? .trailing : .leading
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message-bubble-\(row.id)")
        .accessibilityAction(named: "Reply") {
            if row.isQuotable {
                onQuote()
            }
        }
        .offset(x: dragOffset)
        .modifier(SwipeToQuoteModifier(
            isEnabled: row.isQuotable,
            offset: $dragOffset,
            onQuote: onQuote,
            legacy: swipeToQuote
        ))
    }

    /// MSGR-5.11-IOS: one named action per link ("Open link …"), so assistive technologies can open each link of the
    /// body on its own. Each goes through the same checks as a tap (`MessageLinkOpening`).
    private var linkActions: some View {
        let links = linkMemo.links(in: row.text)
        return ForEach(links.indices, id: \.self) { index in
            Button(MessageLinks.accessibilityActionName(for: links[index], in: row.text)) {
                MessageLinkOpening.open(links[index].url)
            }
        }
    }

    private func quoteBlock(author: String, text: String, onAccent: Bool) -> some View {
        VStack(alignment: .leading, spacing: ConversationStyle.quoteSpacing) {
            Text(author)
                .font(ConversationStyle.quoteAuthorFont)
            Text(text)
                .font(ConversationStyle.quoteFont)
                .lineLimit(2)
        }
        // MSGR-21.2-IOS: a sent bubble's quote takes the entrance ink while it lifts out of the composer.
        .foregroundStyle(
            onAccent ? entranceLook?.ink ?? ConversationStyle.outgoingText : ConversationStyle.incomingText
        )
        .padding(.vertical, ConversationStyle.quoteVerticalPadding)
        .padding(.horizontal, ConversationStyle.quoteHorizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            onAccent ? entranceLook?.quoteFill ?? ConversationStyle.quoteOnAccentFill
                : ConversationStyle.quoteOnSurfaceFill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation-quote")
    }

    /// 6 pt on the tail corner (top leading incoming, top trailing outgoing), 20 pt elsewhere; a sent bubble lifting
    /// out of the composer (MSGR-21.2-IOS) goes there from the field's 15 pt on every corner.
    private func shape(_ outgoing: Bool) -> UnevenRoundedRectangle {
        var tail = ConversationStyle.bubbleTailRadius
        var round = ConversationStyle.bubbleCornerRadius
        if outgoing, let entranceLook {
            tail = ConversationStyle.sendEntranceCornerRadius(tail, progress: entranceLook.cornerProgress)
            round = ConversationStyle.sendEntranceCornerRadius(round, progress: entranceLook.cornerProgress)
        }
        return UnevenRoundedRectangle(
            topLeadingRadius: outgoing ? round : tail,
            bottomLeadingRadius: round,
            bottomTrailingRadius: round,
            topTrailingRadius: outgoing ? tail : round,
            style: .continuous
        )
    }

    private var swipeToQuote: some Gesture {
        DragGesture(minimumDistance: ConversationStyle.composerGap * 2)
            .onChanged { value in
                dragOffset = SwipeToQuote.offset(for: value.translation)
            }
            .onEnded { value in
                if SwipeToQuote.quotes(value.translation) {
                    onQuote()
                }
                withAnimation(.snappy) { dragOffset = 0 }
            }
    }
}

private extension MessageBubbleView {
    var systemRow: some View {
        VStack(spacing: ConversationStyle.systemActionSpacing) {
            systemLine
            if row.action == .resetSecureSession {
                Button(action: onResetSession) {
                    Text(ConversationPresenter.resetSecureSessionTitle)
                        .frame(
                            minWidth: ConversationStyle.minHitTarget,
                            minHeight: ConversationStyle.systemActionHeight
                        )
                        .contentShape(Rectangle())
                }
                .font(ConversationStyle.systemActionFont)
                .foregroundStyle(ConversationStyle.systemActionText)
                .buttonStyle(MsgrPressStyle())
                .chatBackgroundCaptionSurface(when: model.chatBackground != nil)
                .accessibilityIdentifier("message-reset-session-\(row.id)")
            }
        }
        .frame(maxWidth: .infinity)
    }

    var systemLine: some View {
        HStack(spacing: ConversationStyle.systemIconGap) {
            Image(systemName: Self.systemGlyph(for: row))
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.systemIconSize, height: ConversationStyle.systemIconSize)
                .accessibilityHidden(true)
            Text(row.text)
                .font(ConversationStyle.captionFont)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(ConversationStyle.systemText)
        .chatBackgroundCaptionSurface(when: model.chatBackground != nil)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("message-system-\(row.id)")
    }
}

/// Swipe-to-quote's pure geometry: only a drag that is more horizontal than vertical moves or quotes a bubble, so a
/// diagonal scroll through the list never quotes.
enum SwipeToQuote {
    /// The native recognizer calls this BEFORE beginning. Missing or nonfinite motion never claims a gesture.
    static func begins(velocity: CGSize?) -> Bool {
        guard let velocity, velocity.width.isFinite, velocity.height.isFinite else { return false }
        return velocity.width > abs(velocity.height)
    }

    /// How far the bubble follows the drag: the rightward width, clamped to `swipeToQuoteDistance`; 0 for a drag
    /// that is leftward or not horizontally dominant.
    static func offset(for translation: CGSize) -> CGFloat {
        guard translation.width > abs(translation.height) else { return 0 }
        return min(max(translation.width, 0), ConversationStyle.swipeToQuoteDistance)
    }

    /// Whether releasing the drag quotes: rightward past `swipeToQuoteDistance` and more horizontal than vertical.
    static func quotes(_ translation: CGSize) -> Bool {
        translation.width >= ConversationStyle.swipeToQuoteDistance && translation.width > abs(translation.height)
    }
}

/// How `BubbleStack` lays one part of a bubble out.
private enum BubblePart: LayoutValueKey {
    case leading
    /// The time / status line, at the bubble's trailing edge.
    case trailing
    /// The quote block, stretched to the bubble's width.
    case fillsWidth

    static let defaultValue = BubblePart.leading
}

/// A bubble's column: as wide as its widest part (never wider than offered, so text wraps at the 280 pt cap), parts
/// stacked top to bottom — the body leading, the caption trailing, the quote block stretched across.
private struct BubbleStack: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let sizes = measure(subviews, width: proposal.width)
        let height = sizes.map(\.height).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0))
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for subview in subviews {
            let part = subview[BubblePart.self]
            let width = part == .fillsWidth ? bounds.width : nil
            let size = subview.sizeThatFits(ProposedViewSize(width: width ?? bounds.width, height: nil))
            let placedWidth = width ?? min(size.width, bounds.width)
            let x = part == .trailing ? bounds.maxX - placedWidth : bounds.minX
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: placedWidth, height: size.height)
            )
            y += size.height + spacing
        }
    }

    /// Each part's size within `width`; the quote block counts at its natural width (capped), not stretched.
    private func measure(_ subviews: Subviews, width: CGFloat?) -> [CGSize] {
        subviews.map { subview in
            guard subview[BubblePart.self] == .fillsWidth else {
                return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            let natural = subview.sizeThatFits(.unspecified)
            let capped = min(natural.width, width ?? natural.width)
            return subview.sizeThatFits(ProposedViewSize(width: capped, height: nil))
        }
    }
}
