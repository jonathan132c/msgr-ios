import Foundation
import MsgrStorage
import Observation

/// The Chats tab's state (MSGR-4.5-IOS): the rows, folders and request count for the current filter and search,
/// kept live by `ConversationStore.chatList` (GRDB `ValueObservation` inside MsgrStorage), so a message written by any
/// writer on any thread re-renders the list without a relaunch.
///
/// Invariants:
/// - One observation at a time: changing `filter` or `searchText` cancels it and starts one for the new query, and a
///   cancelled observation never applies a snapshot, so a stale result cannot overwrite a newer one.
/// - Search is local SQL only. This module does not link MsgrAPI, so the model cannot reach the network.
/// - The store is opened lazily by the injected factory on `start()`; a failure is `.failed`, retried by the next
///   `start()`.
@Observable
@MainActor
public final class ChatListModel {
    /// Where the list is.
    public enum Phase: Equatable, Sendable {
        /// No snapshot yet.
        case loading
        /// `rows` hold the latest snapshot.
        case ready
        /// The store could not be opened or read.
        case failed
    }

    public private(set) var rows: [ChatRow] = []
    public private(set) var folders: [ChatFolder] = []
    /// Pending message requests (never in `rows`).
    public private(set) var requestCount = 0
    public private(set) var phase: Phase = .loading

    /// The chip selection. Setting it restarts the observation.
    public var filter: ChatFilter = .all {
        didSet {
            if filter != oldValue {
                restartObservation()
            }
        }
    }

    /// The search field's text. Setting it restarts the observation.
    public var searchText = "" {
        didSet {
            if searchText != oldValue {
                restartObservation()
            }
        }
    }

    /// The request row shows only on the unfiltered, unsearched list, and only when a request exists.
    public var showsRequestRow: Bool {
        requestCount > 0 && filter == .all && trimmedSearch.isEmpty
    }

    @ObservationIgnored private let makeStore: @Sendable () throws(MsgrStorageError) -> ConversationStore
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private var store: ConversationStore?
    @ObservationIgnored private var observation: Task<Void, Never>?

    /// `makeStore` opens the encrypted store (on the first `start()`, and again on a later one if it threw); `now`,
    /// `calendar` and `locale` format the row times.
    public init(
        makeStore: @escaping @Sendable () throws(MsgrStorageError) -> ConversationStore,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) {
        self.makeStore = makeStore
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    /// Opens the store (once) and starts observing the current query. Idempotent while an observation runs.
    public func start() {
        guard observation == nil else { return }
        guard resolveStore() != nil else {
            phase = .failed
            return
        }
        restartObservation()
    }

    /// Stops observing (the tab went away).
    public func stop() {
        observation?.cancel()
        observation = nil
    }

    /// Selects a chip.
    public func select(_ filter: ChatFilter) {
        self.filter = filter
    }

    /// Creates a folder (New folder sheet). Throws `.invalidFolderName` / `.folderNameTaken` for the sheet to show.
    @discardableResult
    public func createFolder(name: String) throws(MsgrStorageError) -> ChatFolder {
        try requireStore().createFolder(name: name, createdAt: now())
    }

    /// Files a conversation under a folder, or removes it from its folder when `folderID` is nil (row context menu).
    public func assign(_ conversationID: String, to folderID: String?) throws(MsgrStorageError) {
        try requireStore().assign(conversationID: conversationID, toFolder: folderID)
    }

    /// Opens (creating when needed) the direct conversation with `aci` and returns its id. Only the DEBUG developer
    /// field calls this until username lookup (MSGR-4.9-IOS) lands. Throws `.invalidAci` for a non-UUID.
    @discardableResult
    public func openDirectConversation(aci: String) throws(MsgrStorageError) -> String {
        try requireStore().openOrCreateDirectConversation(aci: aci)
    }

    // MARK: - Observation

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var query: ChatListQuery {
        switch filter {
        case .all:
            ChatListQuery(search: trimmedSearch)
        case .unread:
            ChatListQuery(unreadOnly: true, search: trimmedSearch)
        case let .folder(id):
            ChatListQuery(folderID: id, search: trimmedSearch)
        }
    }

    private func restartObservation() {
        guard let store else { return }
        observation?.cancel()
        let stream = store.chatList(query)
        observation = Task { [weak self] in
            do {
                for try await snapshot in stream {
                    guard !Task.isCancelled, let self else { return }
                    apply(snapshot)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                // The next start() (the tab reappearing) observes again.
                phase = .failed
                observation = nil
            }
        }
    }

    private func apply(_ snapshot: ChatListSnapshot) {
        let presenter = ChatRowPresenter(now: now(), calendar: calendar, locale: locale)
        rows = snapshot.entries.map(presenter.row(for:))
        folders = snapshot.folders
        requestCount = snapshot.requestCount
        phase = .ready
    }

    private func resolveStore() -> ConversationStore? {
        if let store {
            return store
        }
        store = try? makeStore()
        return store
    }

    private func requireStore() throws(MsgrStorageError) -> ConversationStore {
        guard let store = resolveStore() else { throw .couldNotOpenDatabase }
        return store
    }
}
