import MsgrDesign
import SwiftUI

/// The message list's content: the bubbles, then the one-line notices under them (`ConversationListNotices`). Kept
/// apart from the view's body so `ConversationView` stays within the type length limit (MSGR-32.12-IOS moved it, with
/// `ReactionTarget`, into this file, unchanged but for the column list padding, so `ConversationView.swift` stays
/// within the file length limit).
///
/// MSGR-34.2-IOS: a message after a long pause (and the first one) has a day-and-time label above it
/// (`ConversationModel.rowTimeLabels`); after 20 minutes its own gap grows to 12 pt (folded into `rowTopGaps`). The
/// label and its bubble are ONE `VStack` per row, so every `ForEach` element is exactly one lazy-stack child. Observed
/// with the label as a second, optional child: a 982-message chat with 50 labels opened blank on a phone (the stack
/// measured only the 1 pt sentinel, sized all 1,032 children at 1 pt and realized none of them).
///
/// MSGR-4.14-IOS: the stack has no spacing of its own; each element carries the gap above it — `bubbleGap` (3 pt)
/// between two bubbles, `messageSpacing` (10 pt) around system rows, the notices and the sentinel, whose gap sits
/// outside its observed 1 pt frame, so the geometry MSGR-4.12/4.13-IOS read is unchanged. The bubbles' gaps are
/// published by the model once per snapshot (`ConversationModel.rowTopGaps`, MSGR-11.47-IOS), never rebuilt here.
extension ConversationView {
    var messageScrollView: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.rows) { row in
                    VStack(spacing: 0) {
                        // MSGR-34.2-IOS: the day-and-time label of a long pause, above the message it introduces.
                        if let label = model.rowTimeLabels[row.id] {
                            ConversationTimeLabelView(text: label.text, rowID: row.id)
                                .padding(.top, label.gapAbove)
                        }
                        MessageBubbleView(
                            row: row,
                            model: model,
                            onQuote: { model.quote(messageID: row.id) },
                            onResetSession: { model.resetSecureSession() },
                            menu: menu(for: row)
                        )
                        .id(row.id)
                        // MSGR-17.12-IOS / MSGR-11.270-IOS: DEBUG-only, and only the newest row is measured (the one
                        // ConversationOpenRegressionTests reads), so no other row carries a GeometryReader; Release
                        // evaluates neither the id nor the condition.
                        .msgrTestFrame("conversation-row-\(row.id)", when: row.id == model.rows.last?.id)
                        .padding(.top, model.rowTopGaps[row.id] ?? 0)
                        // MSGR-21.2-IOS: a new row's send / receive entrance; a row at rest has no timeline.
                        .modifier(MessageEntranceModifier(
                            entrance: model.rowEntrances[row.id],
                            rowID: row.id,
                            coordinator: scrolling
                        ))
                    }
                }
                ConversationListNotices(model: model) { scrolling.trailingRowMeasured(overhang: $0) }
                Color.clear
                    .frame(height: 1)
                    .id(ConversationScrollCoordinator.bottomID)
                    .accessibilityHidden(true)
                    .conversationSentinelObservation(scrolling)
                    .padding(.top, ConversationListSlot.sentinel.gap(in: model))
            }
            // MSGR-32.12-IOS: the compact screen's paddings, or the column's (24 / 40 / 16 / 40).
            .padding(ConversationStyle.listPadding(for: chrome.layout))
            .conversationScrollSignals(scrolling, onBackgroundPress: model.presentChatBackgroundFlow)
        }
        .conversationSentinelViewport(scrolling)
        .conversationShortContentAlignment()
        .scrollDismissesKeyboard(.interactively)
        // MSGR-5.11-IOS: a tapped message link opens only through `MessageLinkOpening`, which re-checks it.
        .environment(\.openURL, MessageLinkOpening.action)
        .accessibilityIdentifier("conversation-messages")
        // MSGR-17.12-IOS: the list's visible frame, which a laid-out newest row must intersect (DEBUG only).
        .msgrTestFrame("conversation-messages")
        // MSGR-11.32-IOS: the one-line notices are inserted text, which VoiceOver does not read by itself.
        .onChange(of: model.requestNotice) { previous, current in
            if let announcement = ConversationPresenter.requestNoticeAnnouncement(
                previous: previous,
                current: current
            ) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        .onChange(of: model.interactionFailed) { previous, current in
            if let announcement = ConversationPresenter.interactionFailedAnnouncement(
                previous: previous,
                current: current
            ) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        // MSGR-11.202-IOS: the inserted background failure line (`ChatBackgroundStatus`) is announced here.
        .onChange(of: model.chatBackgroundFailed) { previous, current in
            if let announcement = ConversationPresenter.chatBackgroundFailedAnnouncement(
                previous: previous,
                current: current
            ) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        // MSGR-4.17-IOS: the typing row announces itself once, when it appears.
        .onChange(of: model.typingText) { previous, current in
            if let announcement = ConversationPresenter.typingAnnouncement(previous: previous, current: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
            // MSGR-4.30-IOS: its growth is no resize, so at the newest message the list re-pins to show it whole; its
            // removal closes that follow, since a removed row is never measured again.
            if current != nil {
                scrolling.trailingRowChanged()
            } else {
                scrolling.trailingRowEnded()
            }
        }
    }
}

/// The message More reactions is open for.
struct ReactionTarget: Identifiable {
    let id: String
}
