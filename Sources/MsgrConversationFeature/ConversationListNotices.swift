import SwiftUI

/// The one-line notices under the message list's rows, in order: the request notice, the failed interaction, the
/// typing line, the attachment notice, "Message not sent." and the failed load. Its body is several views, so the
/// list's `LazyVStack` lays each out as its own element, exactly as when they were written inline in
/// `ConversationView`.
///
/// MSGR-4.14-IOS: the list has no spacing of its own, so each notice carries the gap above it
/// (`ConversationListSlot.gap(in:)`): the unchanged `messageSpacing`, or none when it opens an empty list.
struct ConversationListNotices: View {
    let model: ConversationModel
    /// MSGR-4.30-IOS: the typing row's bottom overhang below the list's visible edge, each time its layout changes
    /// (`ConversationScrollCoordinator.trailingRowMeasured`); nil before it is inside a scroll view.
    var onTypingRowMeasured: (@MainActor (CGFloat?) -> Void)?

    var body: some View {
        let showsPhoto = model.chatBackground != nil
        if let notice = model.requestNotice {
            Text(notice)
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.systemText)
                .chatBackgroundCaptionSurface(when: showsPhoto)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("conversation-request-notice")
                .padding(.top, ConversationListSlot.requestNotice.gap(in: model))
        }
        if model.interactionFailed {
            Text(ConversationPresenter.interactionFailedText)
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.systemText)
                .chatBackgroundCaptionSurface(when: showsPhoto)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("conversation-interaction-failed")
                .padding(.top, ConversationListSlot.interactionFailed.gap(in: model))
        }
        if let typing = model.typingText ?? model.typingFade?.text {
            // MSGR-11.152-IOS: keep the same row and its animation origin while a receive fades it out. Expiry and
            // a peer's stop still remove it at once; fade cleanup removes its occupied layout slot.
            // MSGR-4.30-IOS: the id lets a re-pin scroll the row itself to the bottom edge (`typingRowID`), and its
            // measured overhang (the sentinel's measure, read off the row) keeps the re-pin going until it is whole.
            TypingIndicatorView(text: typing, fade: model.typingFade, showsPhoto: showsPhoto)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, ConversationListSlot.typing.gap(in: model))
                .id(ConversationScrollCoordinator.typingRowID)
                .onGeometryChange(for: CGFloat?.self) { row in
                    ConversationScrollState.Sample(sentinel: row)?.distanceToBottom
                } action: { overhang in
                    onTypingRowMeasured?(overhang)
                }
        }
        if let notice = model.attachmentNotice {
            Text(notice)
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.noticeText)
                .chatBackgroundCaptionSurface(when: showsPhoto)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("conversation-attachment-notice")
                .padding(.top, ConversationListSlot.attachmentNotice.gap(in: model))
        }
        if model.sendFailed {
            Text("Message not sent.")
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.systemText)
                .chatBackgroundCaptionSurface(when: showsPhoto)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("conversation-send-failed")
                .padding(.top, ConversationListSlot.sendFailed.gap(in: model))
        }
        if model.phase == .failed {
            Text("This conversation could not be loaded.")
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.systemText)
                .chatBackgroundCaptionSurface(when: showsPhoto)
                .accessibilityIdentifier("conversation-load-failed")
                .padding(.top, ConversationListSlot.loadFailed.gap(in: model))
        }
    }
}

/// The elements that may follow the message list's rows, in the order the list draws them (MSGR-4.14-IOS).
enum ConversationListSlot: Int, CaseIterable {
    case requestNotice, interactionFailed, typing, attachmentNotice, sendFailed, loadFailed, sentinel

    /// Whether `model` draws this element.
    @MainActor
    func isPresent(in model: ConversationModel) -> Bool {
        switch self {
        case .requestNotice: model.requestNotice != nil
        case .interactionFailed: model.interactionFailed
        case .typing: model.typingText != nil || model.typingFade != nil
        case .attachmentNotice: model.attachmentNotice != nil
        case .sendFailed: model.sendFailed
        case .loadFailed: model.phase == .failed
        case .sentinel: true
        }
    }

    /// The space above this element: `messageSpacing` once a row or an earlier element is drawn, 0 when it opens an
    /// empty list — what the list's former uniform spacing gave it (`ConversationStyle.trailingGaps`).
    @MainActor
    func gap(in model: ConversationModel) -> CGFloat {
        let present = Self.allCases.map { $0.isPresent(in: model) }
        return ConversationStyle.trailingGaps(hasRows: !model.rows.isEmpty, present: present)[rawValue]
    }
}
