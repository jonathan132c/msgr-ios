import MsgrDesign
import SwiftUI

/// The Message requests list (MSGR-5.7-IOS), opened from the chat list's request row: Back to chats, the title, then
/// one row per pending request (the chat list's row, never a number or an aci). A row opens the conversation, which
/// shows Accept / Block / Report instead of the composer. Registered as the sensitive `.chatList` screen, like the
/// list it comes from, because its rows show decrypted previews.
public struct MessageRequestsView: View {
    private let model: MessageRequestsModel
    private let onBack: @MainActor () -> Void
    private let onOpen: @MainActor (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        model: MessageRequestsModel,
        onBack: @escaping @MainActor () -> Void,
        onOpen: @escaping @MainActor (String) -> Void
    ) {
        self.model = model
        self.onBack = onBack
        self.onOpen = onOpen
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        ConversationRowView(row: row, folders: [], onOpen: { onOpen(row.id) }, onAssign: { _ in })
                            .msgrTestAction("chat-row-\(row.id)") { onOpen(row.id) } // DEBUG probe (MSGR-32.12-IOS)
                    }
                    switch model.notice {
                    case .empty:
                        Text("No message requests")
                            .font(ChatListStyle.captionFont)
                            .foregroundStyle(ChatListStyle.requestSubtitle)
                            .padding(.top, ChatListStyle.sectionSpacing)
                            .accessibilityIdentifier("message-requests-empty")
                    case .failed:
                        // MSGR-11.32-IOS: a store that cannot be opened or read says so, like the chat list does.
                        Text("Message requests could not be loaded.")
                            .font(ChatListStyle.captionFont)
                            .foregroundStyle(ChatListStyle.errorText)
                            .padding(ChatListStyle.screenPadding)
                            .accessibilityIdentifier("message-requests-load-failed")
                    case nil:
                        EmptyView()
                    }
                }
            }
            .accessibilityIdentifier("message-requests-list")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ChatListStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.chatList)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var header: some View {
        HStack(spacing: ChatListStyle.headerButtonSpacing) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.iconSize, height: ChatListStyle.iconSize)
                    .foregroundStyle(ChatListStyle.headerButtonForeground)
                    .frame(width: ChatListStyle.minHitTarget, height: ChatListStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel("Back to chats")
            .accessibilityIdentifier("message-requests-back")
            Text("Message requests")
                .font(ChatListStyle.nameFont)
                .foregroundStyle(ChatListStyle.name)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-message-requests")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ChatListStyle.requestRowInset)
        .frame(minHeight: ChatListStyle.headerHeight)
    }
}
