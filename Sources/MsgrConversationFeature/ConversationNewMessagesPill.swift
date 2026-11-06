import SwiftUI

/// MSGR-21.5-IOS: the "N new messages" pill centred above the composer while messages arrive during a read of
/// history (design/msgr/MessageMotion.dc.html, "Not animated"). ONE accessibility element (`conversation-new-messages`,
/// label = the copy); a tap scrolls to the newest row and hides it. Every visual value comes from `ConversationStyle`.
struct ConversationNewMessagesPill: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(ConversationStyle.newMessagesFont)
                .foregroundStyle(ConversationStyle.newMessagesText)
                .lineLimit(1)
                .padding(.horizontal, ConversationStyle.newMessagesHorizontalPadding)
                .frame(minHeight: ConversationStyle.newMessagesHeight)
                .background(Capsule().fill(ConversationStyle.newMessagesFill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityIdentifier("conversation-new-messages")
    }
}

extension View {
    /// The message list's follow of new messages (MSGR-4.11-IOS) with MSGR-21.5-IOS's exception: a message RECEIVED
    /// while the reader is in history leaves the list where it is and is counted into the pill instead. Applies
    /// `conversationBottomFollow` with the row the list follows, which only a followed change advances.
    func conversationNewMessagesFollow(
        rows: [ConversationRow],
        request: Int,
        coordinator: ConversationScrollCoordinator,
        proxy: ScrollViewProxy
    ) -> some View {
        modifier(ConversationNewMessagesFollow(rows: rows, request: request, coordinator: coordinator, proxy: proxy))
    }
}

/// Owns the decision and the pill. The decision runs in `onChange` of the last row id, during the view update and so
/// BEFORE the grown content produces a new sentinel sample: `coordinator.isAtBottom` is still where the reader was
/// (ConversationScrollState's "judged from the sample taken BEFORE a height change").
private struct ConversationNewMessagesFollow: ViewModifier {
    let rows: [ConversationRow]
    let request: Int
    let coordinator: ConversationScrollCoordinator
    let proxy: ScrollViewProxy
    /// The row `conversationBottomFollow` scrolls to; a received-in-history row does not advance it.
    @State private var followedMessageID: String?
    @State private var newMessages = ConversationPresenter.NewMessages()

    private var pillText: String? {
        ConversationPresenter.newMessagesText(count: newMessages.count)
    }

    func body(content: Content) -> some View {
        content
            .conversationBottomFollow(
                lastMessageID: followedMessageID,
                request: request,
                coordinator: coordinator,
                proxy: proxy
            )
            .overlay(alignment: .bottom) {
                if let pillText {
                    ConversationNewMessagesPill(text: pillText, action: jumpToNewest)
                        .padding(.bottom, ConversationStyle.newMessagesBottomPadding)
                }
            }
            // Reaching the bottom by scrolling hides the pill.
            .onAppear { coordinator.onReachedBottom = { newMessages.cleared() } }
            .onChange(of: rows.last?.id, initial: true) { previous, _ in
                lastRowChanged(from: previous)
            }
            // The pill is inserted, so VoiceOver would not read it by itself (as the typing row, MSGR-4.17-IOS); the
            // announcement is polite (low priority), queued behind what VoiceOver is already saying.
            .onChange(of: pillText) { previous, current in
                if let announcement = ConversationPresenter.newMessagesAnnouncement(
                    previous: previous,
                    current: current
                ) {
                    let speech = ConversationPresenter.newMessagesSpeech(announcement)
                    AccessibilityNotification.Announcement(speech).post()
                }
            }
    }

    private func lastRowChanged(from previousLastID: String?) {
        let arrival = ConversationPresenter.arrival(
            previousLastID: previousLastID,
            rows: rows,
            isAtBottom: coordinator.isAtBottom
        )
        switch arrival {
        case .initial, .follow:
            followedMessageID = rows.last?.id
            newMessages.cleared()
        case let .stay(incoming):
            newMessages.arrived(incoming, isAtBottom: false)
        }
    }

    /// The pill's tap: follow the newest row (by id first, which works deep in history on both follow paths).
    private func jumpToNewest() {
        newMessages.cleared()
        let newest = rows.last?.id
        if followedMessageID == newest {
            coordinator.onFollow?()
        } else {
            followedMessageID = newest
        }
    }
}
