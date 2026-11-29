import Foundation

/// Orders pending wallpaper changes across screens for the same conversation in one app environment.
@MainActor
public final class ChatBackgroundChanges {
    @MainActor
    private final class PendingChange {
        var revision = UUID()
        var load: Task<Void, Never>?
        var write: (revision: UUID, task: Task<Void, Never>)?
    }

    private var pending: [String: PendingChange] = [:]

    public nonisolated init() {}

    private func begin(for conversationID: String) -> PendingChange {
        let change = pending[conversationID] ?? PendingChange()
        change.load?.cancel()
        change.load = nil
        change.revision = UUID()
        pending[conversationID] = change
        return change
    }

    private func finishIfIdle(_ change: PendingChange, for conversationID: String) {
        if pending[conversationID] === change, change.load == nil, change.write == nil {
            pending[conversationID] = nil
        }
    }

    fileprivate func write(
        _ imageData: Data?,
        for conversationID: String,
        using messaging: any ConversationMessaging,
        onFailure: @escaping @MainActor () -> Void
    ) {
        enqueueWrite(
            imageData,
            for: conversationID,
            using: messaging,
            change: begin(for: conversationID),
            onFailure: onFailure
        )
    }

    /// An accepted selection outlives its screen. A newer action can still supersede it during loading.
    fileprivate func load(
        _ loadPhoto: @escaping @MainActor () async throws -> Data?,
        for conversationID: String,
        using messaging: any ConversationMessaging,
        onFailure: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        let change = begin(for: conversationID)
        let revision = change.revision
        let previous = change.write?.task
        let selection = Task {
            defer {
                if change.revision == revision {
                    change.load = nil
                    finishIfIdle(change, for: conversationID)
                }
            }
            // Wait for an in-flight write before loading full-size bytes into memory.
            await previous?.value
            guard !Task.isCancelled, change.revision == revision else { return }
            let data = try? await loadPhoto()
            guard !Task.isCancelled, change.revision == revision else { return }
            if let data {
                await enqueueWrite(
                    data,
                    for: conversationID,
                    using: messaging,
                    change: change,
                    onFailure: onFailure
                ).value
            } else {
                onFailure()
            }
        }
        change.load = selection
        return selection
    }

    @discardableResult
    private func enqueueWrite(
        _ imageData: Data?,
        for conversationID: String,
        using messaging: any ConversationMessaging,
        change: PendingChange,
        onFailure: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        let revision = change.revision
        let previous = change.write?.task
        let write = Task {
            await previous?.value
            do {
                try await messaging.setChatBackground(conversationID: conversationID, imageData: imageData)
            } catch {
                if change.revision == revision {
                    onFailure()
                }
            }
            if change.write?.revision == revision {
                change.write = nil
            }
            finishIfIdle(change, for: conversationID)
        }
        change.write = (revision, write)
        return write
    }
}

/// The change-chat-background flow (MSGR-29.2-IOS). Both entry points present the same flow. Writes go through
/// `ConversationMessaging.setChatBackground`, which strips metadata and stores the photo in the encrypted store.
/// The screen draws the background from its observed snapshot and reports failures through `interactionFailed`.
public extension ConversationModel {
    /// Whether the flow offers Remove photo: only while a background is stored.
    var canRemoveChatBackground: Bool {
        chatBackground != nil
    }

    /// Both entry points open this local-only flow, including in blocked chats and message requests.
    var chatBackgroundAction: (() -> Void)? {
        presentChatBackgroundFlow
    }

    /// Opens the change-chat-background flow.
    func presentChatBackgroundFlow() {
        isChatBackgroundFlowPresented = true
    }

    /// Stores `imageData` (the picked photo) as this conversation's background.
    func setChatBackground(_ imageData: Data) {
        writeChatBackground(imageData)
    }

    /// Restores the default background.
    func removeChatBackground() {
        writeChatBackground(nil)
    }
}

extension ConversationModel {
    @discardableResult
    func loadChatBackground(_ load: @escaping @MainActor () async throws -> Data?) -> Task<Void, Never> {
        resetChatBackgroundFlow()
        return chatBackgroundChanges.load(load, for: conversationID, using: messaging) { [weak self] in
            self?.interactionFailed = true
        }
    }

    private func writeChatBackground(_ imageData: Data?) {
        resetChatBackgroundFlow()
        chatBackgroundChanges.write(imageData, for: conversationID, using: messaging) { [weak self] in
            self?.interactionFailed = true
        }
    }

    private func resetChatBackgroundFlow() {
        isChatBackgroundFlowPresented = false
        interactionFailed = false
    }
}
