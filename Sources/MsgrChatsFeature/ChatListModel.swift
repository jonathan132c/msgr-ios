import Foundation
import MsgrCore
import MsgrStorage
import Observation

/// The Chats tab's state (MSGR-4.5-IOS): the rows, folders and request count for the current filter and search,
/// kept live by `ConversationStore.chatList` (GRDB `ValueObservation` inside MsgrStorage), so a message written by any
/// writer on any thread re-renders the list without a relaunch.
///
/// Invariants:
/// - One observation at a time: changing `filter`, or pausing after typing in `searchText`, cancels it and starts one
///   for the new query, and a cancelled observation never applies a snapshot, so a stale result cannot overwrite a
///   newer one.
/// - Search keystrokes are debounced (`searchDebounce`, MSGR-11.13-IOS): each keystroke cancels the pending restart,
///   so a burst of typing restarts the observation once. A filter chip applies at once and folds in the pending text.
/// - Search is local SQL only. This module does not link MsgrAPI, so the model cannot reach the network; the one
///   network action, the New message username lookup (MSGR-4.9-IOS), goes through the injected `UsernameResolving`
///   seam, and only for a name `Username` accepts.
/// - The store is opened lazily by the injected factory on `start()`, off the main actor (MSGR-11.13-IOS: opening,
///   migrating and seeding the encrypted database never blocks the UI); a failure is `.failed`, retried by the next
///   `start()`, and an open that `stop()` cancelled never touches the model.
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
    /// Whether the Chat folders screen's last reorder (a drag or a Move up / Move down action) was refused by the
    /// store, so the screen tells the user instead of silently snapping back (MSGR-11.50-IOS). Set by
    /// `attemptMoveFolders` / `attemptMoveFolder`; cleared by the next one that succeeds or by
    /// `dismissFolderReorderFailure()`.
    public private(set) var folderReorderFailed = false

    /// The chip selection. Setting it restarts the observation at once (with the current search text).
    public var filter: ChatFilter = .all {
        didSet {
            if filter != oldValue {
                pendingSearch?.cancel()
                pendingSearch = nil
                restartObservation()
            }
        }
    }

    /// The search field's text. Setting it restarts the observation once typing pauses for `searchDebounce`.
    public var searchText = "" {
        didSet {
            if searchText != oldValue {
                scheduleSearchRestart()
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
    @ObservationIgnored private let searchDebounce: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var store: ConversationStore?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var pendingSearch: Task<Void, Never>?
    @ObservationIgnored private let usernameResolver: (any UsernameResolving)?
    @ObservationIgnored private let contactDiscovery: (any ContactDiscovering)?
    @ObservationIgnored private let openSystemSettings: @MainActor () -> Void
    @ObservationIgnored let groupCreator: (any GroupCreating)?
    /// Folder deletion and its Undo (MSGR-4.15-IOS) over the same store factory and sleeper. After a deletion of the
    /// selected folder the list falls back to All (`folderDeleted`). It is handed the store `start()` opens
    /// (`FolderStore.adopt`, MSGR-11.51-IOS), so a delete never opens a second one on the main actor.
    @ObservationIgnored public let folderStore: FolderStore

    /// `makeStore` opens the encrypted store (on the first `start()`, and again on a later one if it threw), off the
    /// main actor; `now`, `calendar` and `locale` format the row times; `searchDebounce` is the typing pause before a
    /// search restarts the observation, waited out by `sleep` (tests inject one); `usernameResolver` is the New message
    /// lookup (nil: Find stays disabled); `contactDiscovery` backs Find contacts (MSGR-2.9-IOS; nil: no entry) and
    /// `openSystemSettings` opens msgr's page in the Settings app.
    /// lookup (nil: Find stays disabled); `groupCreator` is New group (MSGR-6.3-IOS; nil: not offered).
    /// `folderUndoWindow` is how long `folderStore` offers Undo (production: `FolderStore.undoWindow`; a DEBUG UI-test
    /// launch injects its own so the UI tests never race the real 5 s, MSGR-11.51-IOS), waited out by `sleep`.
    public init(
        makeStore: @escaping @Sendable () throws(MsgrStorageError) -> ConversationStore,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent,
        searchDebounce: Duration = .milliseconds(250),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        folderUndoWindow: Duration = FolderStore.undoWindow,
        usernameResolver: (any UsernameResolving)? = nil,
        contactDiscovery: (any ContactDiscovering)? = nil,
        openSystemSettings: @escaping @MainActor () -> Void = {},
        groupCreator: (any GroupCreating)? = nil
    ) {
        self.makeStore = makeStore
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.searchDebounce = searchDebounce
        self.sleep = sleep
        self.usernameResolver = usernameResolver
        self.contactDiscovery = contactDiscovery
        self.openSystemSettings = openSystemSettings
        self.groupCreator = groupCreator
        folderStore = FolderStore(makeStore: makeStore, undoWindow: folderUndoWindow, sleep: sleep)
        folderStore.onDeleted = { [weak self] id in self?.folderDeleted(id) }
    }

    /// Starts observing the current query, first opening the store off the main actor when it is not open yet (a
    /// failed open is `.failed`). Idempotent while an observation runs or an open is in flight.
    public func start() {
        guard observation == nil, opening == nil else { return }
        guard store == nil else {
            restartObservation()
            return
        }
        let makeStore = makeStore
        opening = Task { [weak self] in
            // Detached so the open (SQLCipher key derivation, migrations, the note-to-self write) leaves the main
            // actor however the toolchain schedules nonisolated async work.
            let opened = await Task.detached(priority: .userInitiated) { try? makeStore() }.value
            guard !Task.isCancelled, let self else { return }
            opening = nil
            if store == nil {
                store = opened
            }
            guard let store else {
                phase = .failed
                return
            }
            // MSGR-11.51-IOS: folder deletes reuse this store rather than opening another on the main actor.
            folderStore.adopt(store)
            restartObservation()
        }
    }

    /// The Message requests list's model (MSGR-5.7-IOS) over the same store factory, clock, calendar and locale.
    public func makeRequestsModel() -> MessageRequestsModel {
        MessageRequestsModel(makeStore: makeStore, now: now, calendar: calendar, locale: locale)
    }

    /// Stops observing (the tab went away), cancelling an open in flight and a pending search restart.
    public func stop() {
        opening?.cancel()
        opening = nil
        pendingSearch?.cancel()
        pendingSearch = nil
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

    /// Renames a folder (the Chat folders screen's Edit <name>, MSGR-4.18-IOS). Conversations are filed by the folder's
    /// id, so every one filed under it follows. Throws `.invalidFolderName` / `.folderNameTaken` for the sheet to show.
    @discardableResult
    public func renameFolder(id: String, to name: String) throws(MsgrStorageError) -> ChatFolder {
        try requireStore().renameFolder(id: id, to: name)
    }

    /// Moves the user folders at `source` (offsets into `folders`, as SwiftUI's `onMove` reports them) to before
    /// `destination` and stores the new order (MSGR-4.18-IOS). The All and Unread chips are not folders, so they can
    /// never move. The observation then republishes `folders` in the stored order.
    public func moveFolders(fromOffsets source: IndexSet, toOffset destination: Int) throws(MsgrStorageError) {
        let current = folders
        guard source.allSatisfy({ current.indices.contains($0) }), (0 ... current.count).contains(destination) else {
            throw .writeFailed
        }
        let moving = source.map { current[$0] }
        var reordered = current.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertion = destination - source.count(in: 0 ..< destination)
        reordered.insert(contentsOf: moving, at: insertion)
        guard reordered.map(\.id) != current.map(\.id) else { return }
        try requireStore().reorderFolders(ids: reordered.map(\.id))
        // The list shows the stored order at once (a List drop must not snap back while the observation catches up);
        // the observation then republishes the same folders, so nothing changes again.
        folders = reordered.enumerated().map { position, folder in
            ChatFolder(id: folder.id, name: folder.name, position: position, chatCount: folder.chatCount)
        }
    }

    /// Moves one folder up (`by: -1`) or down (`by: 1`): the reorder handle's accessibility actions (MSGR-4.18-IOS),
    /// for anyone who cannot drag. A move past either end does nothing.
    public func moveFolder(id: String, by step: Int) throws(MsgrStorageError) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let target = index + step
        guard folders.indices.contains(target), target != index else { return }
        try moveFolders(fromOffsets: IndexSet(integer: index), toOffset: step > 0 ? target + 1 : target)
    }

    /// A folder was deleted (`folderStore`, MSGR-4.15-IOS): its row and chip go at once, and when it was the selected
    /// chip the list selects All (which restarts the observation). The observation then republishes the same folders.
    private func folderDeleted(_ id: String) {
        folders = folders.filter { $0.id != id }.enumerated().map { position, folder in
            ChatFolder(id: folder.id, name: folder.name, position: position, chatCount: folder.chatCount)
        }
        if filter == .folder(id) {
            filter = .all
        }
    }

    /// Files a conversation under a folder, or removes it from its folder when `folderID` is nil (row context menu).
    public func assign(_ conversationID: String, to folderID: String?) throws(MsgrStorageError) {
        try requireStore().assign(conversationID: conversationID, toFolder: folderID)
    }

    /// Opens (creating when needed) the direct conversation with `aci` and returns its id: the username lookup's last
    /// step, the DEBUG developer field's and Find contacts'. `contactName` (MSGR-2.12-IOS) is the chosen contact's
    /// address-book name, remembered in the same transaction as the conversation's last fallback name (after the
    /// profile name and the username), so it never reads "Unknown". Throws `.invalidAci` for a non-UUID.
    @discardableResult
    public func openDirectConversation(aci: String, contactName: String? = nil) throws(MsgrStorageError) -> String {
        try requireStore().openOrCreateDirectConversation(aci: aci, knownContactName: contactName)
    }

    /// Whether the New message sheet can look a username up.
    public var canLookUpUsernames: Bool {
        usernameResolver != nil
    }

    /// Whether New message offers Find contacts (MSGR-2.9-IOS).
    public var canFindContacts: Bool {
        contactDiscovery != nil
    }

    /// Find contacts (MSGR-2.9-IOS) for the New message sheet, or nil when this launch has no discovery. Building it
    /// never asks for Contacts access.
    public func makeFindContacts() -> FindContactsModel? {
        guard let contactDiscovery else { return nil }
        return FindContactsModel(
            discovering: contactDiscovery,
            openSettings: openSystemSettings,
            open: { [weak self] aci, contactName in
                try? self?.openDirectConversation(aci: aci, contactName: contactName)
            }
        )
    }

    /// New message's Find (MSGR-4.9-IOS): canonicalises `raw` (`Username`, so `Rowan.42` is `rowan.42`), looks it up,
    /// and opens (creating when needed) the direct conversation with the account it points at. Text that cannot be a
    /// username is `.notFound` without any lookup. The validated username is remembered as the peer's local fallback
    /// name in the same transaction (MSGR-2.9-IOS), so the conversation reads it instead of "Unknown" until a decrypted
    /// profile name arrives. Nothing here logs the name.
    public func openConversation(username raw: String) async -> UsernameLookupOutcome {
        guard let username = Username(raw) else { return .notFound }
        guard let usernameResolver else { return .failed }
        switch await usernameResolver.aci(for: username) {
        case let .found(aci):
            do throws(MsgrStorageError) {
                return try .opened(
                    conversationID: requireStore().openOrCreateDirectConversation(aci: aci, knownUsername: username)
                )
            } catch {
                return .failed
            }
        case .notFound:
            return .notFound
        case .failed:
            return .failed
        }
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

    /// Restarts the observation once `searchDebounce` passes without another keystroke; the query reads the search
    /// text as it is then.
    private func scheduleSearchRestart() {
        pendingSearch?.cancel()
        let sleep = sleep
        let delay = searchDebounce
        pendingSearch = Task { [weak self] in
            guard await (try? sleep(delay)) != nil, !Task.isCancelled, let self else { return }
            pendingSearch = nil
            restartObservation()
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

    /// The synchronous fallback for the user actions (folders, direct conversations), which are reachable only once
    /// `start()` has opened the store.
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

// MARK: - Reorder failures (MSGR-11.50-IOS)

/// Kept outside the class body so the model stays within SwiftLint's type_body_length.
public extension ChatListModel {
    /// The Chat folders screen's drag (`onMove`): `moveFolders`, with a refusal (a stale folder list, bad offsets, an
    /// unopenable store) recorded in `folderReorderFailed` for the screen to show rather than swallowed. Nothing is
    /// written and `folders` is unchanged when it fails.
    func attemptMoveFolders(fromOffsets source: IndexSet, toOffset destination: Int) {
        recordReorder { () throws(MsgrStorageError) in
            try moveFolders(fromOffsets: source, toOffset: destination)
        }
    }

    /// The reorder handle's Move up / Move down actions: `moveFolder`, recording a refusal like `attemptMoveFolders`.
    func attemptMoveFolder(id: String, by step: Int) {
        recordReorder { () throws(MsgrStorageError) in
            try moveFolder(id: id, by: step)
        }
    }

    /// Hides the reorder failure (the screen went away).
    func dismissFolderReorderFailure() {
        folderReorderFailed = false
    }

    private func recordReorder(_ move: () throws(MsgrStorageError) -> Void) {
        do throws(MsgrStorageError) {
            try move()
            folderReorderFailed = false
        } catch {
            folderReorderFailed = true
        }
    }
}
