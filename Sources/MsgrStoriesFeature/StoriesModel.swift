import Foundation
import MsgrStorage
import Observation

/// The production list observation. Opening, purging and SQLite work run off the main actor.
@MainActor
@Observable
public final class StoriesModel {
    public enum Phase: Equatable, Sendable { case loading, ready, failed }
    public private(set) var phase: Phase = .loading
    public private(set) var rows: [StoryListRow] = []
    public private(set) var ownInitials: String
    public private(set) var revision = 0
    @ObservationIgnored private let makeStore: @Sendable () throws -> StoryStore
    @ObservationIgnored private let now: @Sendable () -> Int64
    @ObservationIgnored private let loadOwnInitials: @Sendable () -> String?
    @ObservationIgnored private let observe: @MainActor (StoryStore) -> AsyncThrowingStream<[StoryListRow], any Error>
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    public init(
        makeStore: @escaping @Sendable () throws -> StoryStore,
        ownInitials: String = "ME",
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        loadOwnInitials: @escaping @Sendable () -> String? = { nil },
        observe: @escaping @MainActor (StoryStore) -> AsyncThrowingStream<[StoryListRow], any Error> = { $0.updates() }
    ) {
        self.makeStore = makeStore
        self.ownInitials = ownInitials
        self.now = now
        self.loadOwnInitials = loadOwnInitials
        self.observe = observe
    }

    public var sections: StoriesSections {
        _ = revision
        return StoriesPresenter.sections(rows, now: now())
    }

    /// Every tab appearance purges again, even when the model already owns an observation.
    public func appear() async {
        stop()
        let token = generation
        let makeStore = makeStore
        let now = now
        let loadOwnInitials = loadOwnInitials
        let opened = await Task.detached { () -> (StoryStore?, String?) in
            guard let store = try? makeStore() else { return (nil, nil) }
            _ = try? store.deleteExpired(now: now())
            return (store, loadOwnInitials())
        }.value
        guard !Task.isCancelled, generation == token else { return }
        revision += 1
        if let initials = opened.1, !initials.isEmpty {
            ownInitials = initials
        }
        guard let store = opened.0 else { phase = .failed; return }
        let stream = observe(store)
        observation = Task { [weak self] in
            do {
                for try await rows in stream {
                    guard !Task.isCancelled, let self, generation == token else { return }
                    self.rows = rows
                    phase = .ready
                }
            } catch {
                guard !Task.isCancelled, let self, generation == token else { return }
                rows = []
                phase = .failed
            }
        }
    }

    /// Drop the previous snapshot too: Privacy may clear the database while this observation is stopped.
    /// Reintroducing the tab must not briefly render rows from before the clear.
    public func stop() {
        generation = UUID()
        observation?.cancel()
        observation = nil
        rows = []
        phase = .loading
    }

    /// An expiry sweep invalidates presentation even if physical deletion failed and SQLite emitted no change.
    public func refreshTime() {
        revision += 1
    }

    deinit { observation?.cancel() }
}
