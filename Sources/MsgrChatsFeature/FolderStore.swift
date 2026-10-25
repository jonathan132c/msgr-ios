import Foundation
import MsgrStorage
import Observation

/// Deleting a chat folder and undoing it (MSGR-4.15-IOS, design/msgr/Folders.dc.html): the ONE implementation of
/// both. The Chat folders screen calls it through `ChatListModel.folderStore`, and MSGR-4.16-IOS's chip menu reuses
/// it with its own toast copy (`delete(_:toastText:)`); nothing else deletes or restores a folder.
///
/// Invariants:
/// - Confirmation first: `requestDelete` only raises `pendingDelete` (the sheet); `cancelDelete` clears it and writes
///   nothing; only `confirmDelete` (or `delete`) writes.
/// - The write is `ConversationStore.deleteFolder` — one transaction that unfiles the folder's chats, deletes the
///   row and compacts the positions; no chat is ever deleted. Its `DeletedFolder` snapshot (the old place in the
///   order and the exact conversations it held) is kept while the toast shows.
/// - Undo is offered for `undoWindow` (5 s), waited out by the injected `sleep` (tests pin it). `undo()` inside the
///   window restores that snapshot (`ConversationStore.restoreFolder`, one transaction) and ends the window; when the
///   window runs out the snapshot is dropped, the toast goes and the deletion stands — a later `undo()` does nothing.
///   A second deletion replaces the first's toast and window (the first deletion stands).
/// - Local only: this module cannot link MsgrAPI, so neither path can reach the network. Builds on macOS.
@Observable
@MainActor
public final class FolderStore {
    /// How long Undo is offered after a deletion.
    public nonisolated static let undoWindow: Duration = .seconds(5)

    /// The toast shown after a deletion: the deleted folder's name and the line the caller asked for.
    public struct Toast: Equatable, Sendable {
        public let folderName: String
        public let text: String

        public init(folderName: String, text: String) {
            self.folderName = folderName
            self.text = text
        }
    }

    /// The folder whose Delete was tapped and whose confirmation sheet is up, or nil.
    public private(set) var pendingDelete: ChatFolder?
    /// The Undo toast, while the undo window is open.
    public private(set) var toast: Toast?

    /// Called with the deleted folder's id after every committed deletion (the chat list's selected-chip fallback).
    @ObservationIgnored var onDeleted: (@MainActor (String) -> Void)?

    @ObservationIgnored private let makeStore: @Sendable () throws(MsgrStorageError) -> ConversationStore
    @ObservationIgnored private let undoWindow: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var store: ConversationStore?
    @ObservationIgnored private var deleted: DeletedFolder?
    @ObservationIgnored private var window: Task<Void, Never>?
    /// Bumped by every deletion and undo, so only the latest window's expiry can clear the toast.
    @ObservationIgnored private var generation = 0

    /// `makeStore` opens the encrypted store on the first write (a failure is `.couldNotOpenDatabase`, retried by the
    /// next one); `undoWindow` passes through `sleep` (tests inject one).
    public init(
        makeStore: @escaping @Sendable () throws(MsgrStorageError) -> ConversationStore,
        undoWindow: Duration = FolderStore.undoWindow,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.makeStore = makeStore
        self.undoWindow = undoWindow
        self.sleep = sleep
    }

    /// Hands over the store `ChatListModel.start()` already opened off the main actor (MSGR-11.51-IOS), so the first
    /// delete or undo reuses it instead of running `makeStore` — opening the database and writing Note to Self —
    /// synchronously on the main actor. Does nothing once a store is held; `makeStore` stays the fallback.
    func adopt(_ opened: ConversationStore) {
        if store == nil {
            store = opened
        }
    }

    /// Delete <name> was tapped: shows the confirmation sheet. Writes nothing.
    public func requestDelete(_ folder: ChatFolder) {
        pendingDelete = folder
    }

    /// The sheet's Cancel: closes it. The folder and every assignment stay as they are.
    public func cancelDelete() {
        pendingDelete = nil
    }

    /// The sheet's Delete folder: deletes the pending folder (see `delete(_:toastText:)`). The sheet closes either way;
    /// a failed write throws and changes nothing.
    public func confirmDelete(toastText: String? = nil) throws(MsgrStorageError) {
        guard let folder = pendingDelete else { return }
        pendingDelete = nil
        try delete(folder, toastText: toastText)
    }

    /// Deletes `folder` in one transaction and opens the undo window, showing `toastText` (default: the Chat folders
    /// screen's `Deleted "<name>"`). Throws the store's error and changes nothing when the write fails.
    public func delete(_ folder: ChatFolder, toastText: String? = nil) throws(MsgrStorageError) {
        let snapshot = try requireStore().deleteFolder(id: folder.id)
        deleted = snapshot
        toast = Toast(folderName: snapshot.name, text: toastText ?? ChatFoldersPresenter.deletedToast(snapshot.name))
        onDeleted?(snapshot.id)
        openWindow()
    }

    /// The toast's Undo: inside the window, restores the deleted folder at its old place with exactly the
    /// conversations it held, and ends the window. After the window (or a second time) it does nothing. The snapshot
    /// is used once: a refused restore (`.folderNameTaken` when that name was taken meanwhile) throws, writes nothing
    /// and leaves the deletion standing.
    public func undo() throws(MsgrStorageError) {
        guard let snapshot = deleted else { return }
        closeWindow()
        try requireStore().restoreFolder(snapshot)
    }

    // MARK: - The undo window

    private func openWindow() {
        window?.cancel()
        generation += 1
        let generation = generation
        let sleep = sleep
        let delay = undoWindow
        window = Task { [weak self] in
            guard await (try? sleep(delay)) != nil, !Task.isCancelled, let self else { return }
            expire(generation)
        }
    }

    /// The window ran out: the deletion stands.
    private func expire(_ generation: Int) {
        guard generation == self.generation else { return }
        window = nil
        deleted = nil
        toast = nil
    }

    /// Undo ended the window early.
    private func closeWindow() {
        window?.cancel()
        window = nil
        generation += 1
        deleted = nil
        toast = nil
    }

    private func requireStore() throws(MsgrStorageError) -> ConversationStore {
        if let store {
            return store
        }
        guard let opened = try? makeStore() else { throw .couldNotOpenDatabase }
        store = opened
        return opened
    }
}
