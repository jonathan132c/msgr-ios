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
            didSet { show() }
        }

        var write: (revision: UUID, task: Task<Void, Never>)? {
            didSet { show() }
        }

        /// Whether the latest action is Remove photo (MSGR-11.202-IOS), so its progress never names the photo it
        /// may still be waiting behind.
        var isRemoval = false {
            didSet { show() }
        }

        var isPending: Bool {
            load != nil || write != nil
        }

        /// Mirrors the pending state onto the attached screen.
        func show() {
            guard let model = screen else { return }
            model.isChatBackgroundLoading = isPending
            model.isChatBackgroundRemoving = isPending && isRemoval
        }
    }

    private var pending: [String: PendingChange] = [:]

    public nonisolated init() {}

    func attach(_ model: ConversationModel) {
        let id = model.conversationID
        let change = pending[id] ?? PendingChange()
        pending[id] = change
        change.screen = model
        change.show()
        if change.failed {
            model.chatBackgroundFailed = true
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

    /// MSGR-11.202-IOS: reported beside the header's progress, not in the message list's interaction row, which a
    /// reader of older messages would not see.
    private func reportFailure(_ change: PendingChange) {
        if let model = change.screen {
            model.chatBackgroundFailed = true
        } else {
            change.failed = true
        }
    }

    private func begin(for conversationID: String, removal: Bool) -> PendingChange {
        let change = pending[conversationID] ?? PendingChange()
        change.load?.cancel()
        change.load = nil
        change.failed = false
        change.revision = UUID()
        change.isRemoval = removal
        pending[conversationID] = change
        return change
    }

    private func finishIfIdle(_ change: PendingChange, for conversationID: String) {
        guard change.load == nil, change.write == nil, change.screen == nil, !change.failed else { return }
        if pending[conversationID] === change {
            pending[conversationID] = nil
        }
    }

    /// MSGR-11.202-IOS: a Remove repeated while the previous removal's write is still queued adds no second write —
    /// that write already ends at the default background. A removal is the latest action, so no load is pending to
    /// cancel, and its revision is kept, so its own failure is still reported once.
    fileprivate func remove(for conversationID: String, using messaging: any ConversationMessaging) {
        if let change = pending[conversationID], change.isRemoval, change.write != nil {
            return
        }
        enqueueWrite(nil, for: conversationID, using: messaging, change: begin(for: conversationID, removal: true))
    }

    /// An accepted selection outlives its screen. A newer action can still supersede it during loading.
    fileprivate func load(
        _ loadPhoto: @escaping @MainActor () async throws -> ChatBackgroundFile?,
        for conversationID: String,
        using messaging: any ConversationMessaging
    ) -> Task<Void, Never> {
        let change = begin(for: conversationID, removal: false)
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

    /// MSGR-29.3-IOS: the failure line's Dismiss. Only clears the line — it writes nothing and leaves the picker, any
    /// pending change and the message list's interaction row as they are, so the background flow stays usable.
    func dismissChatBackgroundFailure() {
        chatBackgroundFailed = false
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
        chatBackgroundFailed = false
    }
}
