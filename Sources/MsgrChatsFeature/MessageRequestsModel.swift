import Foundation
import MsgrStorage
import Observation

/// The Message requests list (MSGR-5.7-IOS): every pending, unblocked request, newest first, kept live by
/// `ConversationStore.requests` (GRDB `ValueObservation` inside MsgrStorage), so an Accept, Block or Report — or a new
/// request arriving — redraws it. Built by `ChatListModel.makeRequestsModel()`, so it shares the chat list's store
/// factory, clock, calendar and locale. Like the chat list, it never reaches the network and never sees an aci.
@Observable
@MainActor
public final class MessageRequestsModel {
    public private(set) var rows: [ChatRow] = []
    public private(set) var phase: ChatListModel.Phase = .loading

    /// The one line the list shows instead of (or below) its rows (MSGR-11.32-IOS).
    public enum Notice: Equatable, Sendable {
        /// Loaded, and there is no pending request.
        case empty
        /// The store could not be opened or its observation failed: say so instead of a blank screen.
        case failed
    }

    /// What the list says besides its rows: `.failed` once loading failed, `.empty` when loaded with no request,
    /// otherwise nothing (still loading, or rows to show).
    public var notice: Notice? {
        switch phase {
        case .failed: .failed
        case .ready where rows.isEmpty: .empty
        default: nil
        }
    }

    @ObservationIgnored private let makeStore: @Sendable () throws(MsgrStorageError) -> ConversationStore
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private var observation: Task<Void, Never>?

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

    /// Opens the store off the main actor and observes the requests. Idempotent while an observation runs.
    public func start() {
        guard observation == nil else { return }
        let makeStore = makeStore
        observation = Task { [weak self] in
            let opened = await Task.detached(priority: .userInitiated) { try? makeStore() }.value
            guard !Task.isCancelled, let self else { return }
            guard let opened else {
                phase = .failed
                observation = nil
                return
            }
            do {
                for try await entries in opened.requests() {
                    guard !Task.isCancelled else { return }
                    apply(entries)
                }
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed
                observation = nil
            }
        }
    }

    /// Stops observing (the screen went away).
    public func stop() {
        observation?.cancel()
        observation = nil
    }

    private func apply(_ entries: [ChatListEntry]) {
        let presenter = ChatRowPresenter(now: now(), calendar: calendar, locale: locale)
        rows = entries.map(presenter.row(for:))
        phase = .ready
    }
}
