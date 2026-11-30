import Foundation

/// Orders pending wallpaper changes across screens for the same conversation in one app environment.
@MainActor
public final class ChatBackgroundChanges {
    @MainActor
    private final class PendingChange {
        var revision = UUID()
        weak var screen: ConversationModel?
        var failed = false
        var load: Task<Void, Never>? {
            didSet { screen?.isChatBackgroundLoading = isPending }
        }

        var write: (revision: UUID, task: Task<Void, Never>)? {
            didSet { screen?.isChatBackgroundLoading = isPending }
        }

        var isPending: Bool {
            load != nil || write != nil
        }
    }

    private var pending: [String: PendingChange] = [:]

    public nonisolated init() {}

    func attach(_ model: ConversationModel) {
        let id = model.conversationID
        let change = pending[id] ?? PendingChange()
        pending[id] = change
        change.screen = model
        model.isChatBackgroundLoading = change.isPending
        if change.failed {
            model.interactionFailed = true
            change.failed = false
        }
    }

    func detach(_ model: ConversationModel) {
        let id = model.conversationID
        if let change = pending[id], change.screen === model {
            change.screen = nil
            finishIfIdle(change, for: id)
        }
    }

    private func reportFailure(_ change: PendingChange) {
        if let model = change.screen {
            model.interactionFailed = true
        } else {
            change.failed = true
        }
    }

    private func begin(for conversationID: String) -> PendingChange {
        let change = pending[conversationID] ?? PendingChange()
        change.load?.cancel()
        change.load = nil
        change.failed = false
        change.revision = UUID()
        pending[conversationID] = change
        return change
    }

    private func finishIfIdle(_ change: PendingChange, for conversationID: String) {
        guard change.load == nil, change.write == nil, change.screen == nil, !change.failed else { return }
        if pending[conversationID] === change {
            pending[conversationID] = nil
        }
    }

    fileprivate func remove(for conversationID: String, using messaging: any ConversationMessaging) {
        enqueueWrite(nil, for: conversationID, using: messaging, change: begin(for: conversationID))
    }

    /// An accepted selection outlives its screen. A newer action can still supersede it during loading.
    fileprivate func load(
        _ loadPhoto: @escaping @MainActor () async throws -> ChatBackgroundFile?,
        for conversationID: String,
        using messaging: any ConversationMessaging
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
            // Finish the preceding write before importing the next selection.
            await previous?.value
            guard !Task.isCancelled, change.revision == revision else { return }
            let photo = try? await loadPhoto()
            guard !Task.isCancelled, change.revision == revision else { return }
            if let photo {
                defer { withExtendedLifetime(photo) {} }
                await enqueueWrite(photo.url, for: conversationID, using: messaging, change: change).value
            } else {
                reportFailure(change)
            }
        }
        change.load = selection
        return selection
    }

    @discardableResult
    private func enqueueWrite(
        _ photoURL: URL?,
        for conversationID: String,
        using messaging: any ConversationMessaging,
        change: PendingChange
    ) -> Task<Void, Never> {
        let revision = change.revision
        let previous = change.write?.task
        let write = Task {
            await previous?.value
            do {
                try await messaging.setChatBackground(conversationID: conversationID, photoURL: photoURL)
            } catch {
                if change.revision == revision {
                    reportFailure(change)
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

public extension ConversationModel {
    var canRemoveChatBackground: Bool {
        chatBackground != nil || isChatBackgroundLoading
    }

    /// The overflow menu opens the picker on iOS and the background options on platforms without that picker.
    var chatBackgroundAction: (() -> Void)? {
        #if os(iOS)
            chooseChatBackgroundPhoto
        #else
            presentChatBackgroundFlow
        #endif
    }

    func presentChatBackgroundFlow() {
        isChatBackgroundFlowPresented = true
    }

    internal func chooseChatBackgroundPhoto() {
        isChatBackgroundFlowPresented = false
        #if os(iOS)
            isChatBackgroundPickerPresented = true
        #elseif DEBUG
            if let fixture = ChatBackgroundUITestPick.photo {
                setChatBackground(fixture)
            }
        #endif
    }

    /// Applies a photo whose encoded bytes the caller already holds.
    func setChatBackground(_ imageData: Data) {
        loadChatBackground { try await ChatBackgroundFile(data: imageData) }
    }

    func removeChatBackground() {
        resetChatBackgroundFlow()
        chatBackgroundChanges.remove(for: conversationID, using: messaging)
    }

    @discardableResult
    internal func loadChatBackground(
        _ load: @escaping @MainActor () async throws -> ChatBackgroundFile?
    ) -> Task<Void, Never> {
        resetChatBackgroundFlow()
        return chatBackgroundChanges.load(load, for: conversationID, using: messaging)
    }

    private func resetChatBackgroundFlow() {
        isChatBackgroundFlowPresented = false
        isChatBackgroundPickerPresented = false
        interactionFailed = false
    }
}
