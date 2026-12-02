import MsgrDesign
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
                .msgrPressFill(ConversationStyle.newMessagesFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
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

/// The coordinator stores this callback, so it must own only the pill's binding, never the coordinator-owning modifier.
@MainActor
enum ConversationNewMessagesFollowCallbacks {
    static func reachedBottom(
        _ newMessages: Binding<ConversationPresenter.NewMessages>
    ) -> @MainActor () -> Void {
        {
            guard ConversationPresenter.newMessagesText(count: newMessages.wrappedValue.count) != nil else { return }
            newMessages.wrappedValue.cleared()
        }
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
    /// The row `conversationBottomFollow` scrolls to as of the last decided change; a received-in-history row does
    /// not advance it.
    @State private var followedMessageID: String?
    /// The last row id `lastRowChanged` has decided.
    @State private var decidedLastID: String?
    @State private var newMessages = ConversationPresenter.NewMessages()

    private var pillText: String? {
        ConversationPresenter.newMessagesText(count: newMessages.count)
    }

    /// The row the list follows in THIS update pass: a new last row that is not received in history is followed at
    /// once, in the same pass that installs it (MSGR-4.11-IOS's timing, `rows.last?.id` passed straight through), not
    /// one pass later once `onChange` has stored the decision; only a `.stay` arrival keeps the previous row.
    private var followedInThisPass: String? {
        let latest = rows.last?.id
        guard latest != decidedLastID else { return followedMessageID }
        switch ConversationPresenter.arrival(
            previousLastID: decidedLastID,
            rows: rows,
            isAtBottom: coordinator.isAtBottom
        ) {
        case .initial, .follow: return latest
        case .stay: return followedMessageID
        }
    }

    func body(content: Content) -> some View {
        content
            .conversationBottomFollow(
                lastMessageID: followedInThisPass,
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
            // Reaching the bottom by scrolling hides the pill. With no pill up nothing is written, so a return to the
            // bottom (a drag's release, MSGR-4.13-IOS) never invalidates the list.
            .onAppear {
                coordinator.onReachedBottom = ConversationNewMessagesFollowCallbacks.reachedBottom($newMessages)
            }
            .onChange(of: rows.last?.id, initial: true) { _, _ in
                lastRowChanged()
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

    private func lastRowChanged() {
        let arrival = ConversationPresenter.arrival(
            previousLastID: decidedLastID,
            rows: rows,
            isAtBottom: coordinator.isAtBottom
        )
        decidedLastID = rows.last?.id
        switch arrival {
        case .initial, .follow:
            followedMessageID = rows.last?.id
            clearNewMessages()
        case let .stay(incoming):
            newMessages.arrived(incoming, isAtBottom: false)
        }
    }

    /// Hides the pill, writing the state only when there is a count to clear.
    private func clearNewMessages() {
        guard pillText != nil else { return }
        newMessages.cleared()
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
