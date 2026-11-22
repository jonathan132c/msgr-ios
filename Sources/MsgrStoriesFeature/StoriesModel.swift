import Foundation
import MsgrStorage
import Observation
import SwiftUI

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
    /// The open story viewer (MSGR-23.12-IOS), presented full screen over the tab while set.
    public private(set) var viewer: StoryViewerModel?
    @ObservationIgnored private let viewerSeams: StoryViewerSeams
    /// DEBUG UI-test controls the shell lays over an open viewer; nil in every other launch.
    @ObservationIgnored public var viewerAccessory: (@MainActor (StoryViewerModel) -> AnyView)?
    /// The open text-story composer (MSGR-23.14-IOS), presented full screen over the tab while set.
    public private(set) var composer: StoryComposerModel?
    @ObservationIgnored private let composerSeams: StoryComposeSeams

    public init(
        makeStore: @escaping @Sendable () throws -> StoryStore,
        ownInitials: String = "ME",
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        loadOwnInitials: @escaping @Sendable () -> String? = { nil },
        observe: @escaping @MainActor (StoryStore) -> AsyncThrowingStream<[StoryListRow], any Error> = { $0.updates() },
        viewerSeams: StoryViewerSeams = .unavailable,
        composerSeams: StoryComposeSeams = .unavailable
    ) {
        self.makeStore = makeStore
        self.ownInitials = ownInitials
        self.now = now
        self.loadOwnInitials = loadOwnInitials
        self.observe = observe
        self.viewerSeams = viewerSeams
        self.composerSeams = composerSeams
    }

    /// New text story and the My story card open the composer on its Text tab; New photo story (MSGR-23.9-IOS) on its
    /// Photo tab. Once: a second tap is ignored.
    public func openComposer(on tab: StoryComposerTab = .text) {
        guard composer == nil, viewer == nil else { return }
        let opened = StoryComposerModel(
            seams: composerSeams, initialTab: tab, onClose: { [weak self] in self?.composer = nil }
        )
        #if DEBUG
            opened.uiTestMediaSource = composerMediaSource
        #endif
        composer = opened
    }

    #if DEBUG
        /// DEBUG builds only (MSGR-23.9-IOS): what the composer's pick button picks in a UI-test launch instead of
        /// presenting the out-of-process PhotosPicker (`-msgr-ui-test-story-media`); nil everywhere else.
        @ObservationIgnored public var composerMediaSource: (@MainActor (StoryComposerTab) -> StoryMedia?)?
    #endif

    /// The composer's cover was dismissed from outside it (the system, a binding reset): nothing is posted, and its
    /// picked media is released so a video's temporary copy is deleted (MSGR-23.9-IOS).
    public func closeComposer() {
        composer?.closedFromOutside()
        composer = nil
    }

    /// Opens the viewer at `rowID`'s first unviewed story, over the tab's current order (New, then Viewed) snapshotted
    /// now, so a story marked viewed while watching never reorders the rows still to come.
    public func openViewer(rowID: String) {
        let sections = sections
        let rows = (sections.new + sections.viewed).map {
            StoryViewerModel.Row(id: $0.id, name: $0.name, initials: $0.initials, tintIndex: $0.tintIndex)
        }
        guard viewer == nil, composer == nil, let start = rows.firstIndex(where: { $0.id == rowID }) else { return }
        isViewerOnScreen = true
        viewer = StoryViewerModel(
            rows: rows, startRow: start, makeStore: makeStore, now: now, seams: viewerSeams,
            onDismiss: { [weak self] in self?.viewer = nil }
        )
    }

    /// Whether the viewer's cover is on screen: set as it opens, cleared only once its dismissal finished (the
    /// cover's `onDismiss`), so the shell can wait before navigating elsewhere (Go to chat).
    public private(set) var isViewerOnScreen = false

    public func viewerDidDisappear() {
        isViewerOnScreen = false
    }

    /// The cover was dismissed from outside the viewer (the system, a binding reset).
    public func closeViewer() {
        viewer?.dismiss()
        viewer = nil
    }

    public var sections: StoriesSections {
        _ = revision
        return StoriesPresenter.sections(rows, now: now())
    }

    /// Every tab appearance purges again, even when the model already owns an observation. A live observation is kept
    /// (MSGR-11.173-IOS): closing the viewer re-runs the list's `.task`, and the observation StoriesView's onDisappear
    /// left running under the cover is reused — never stopped, cleared to `.loading` and restarted.
    public func appear() async {
        let reusesObservation = observation != nil && phase != .failed
        if !reusesObservation {
            stop()
        }
        let token = generation
        let opened = await openAndPurge()
        guard !Task.isCancelled, generation == token else { return }
        applyPurged(opened)
        guard !reusesObservation else { return }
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

    /// Opens a store and purges expired stories off the main actor, reading the own initials alongside.
    private func openAndPurge() async -> (StoryStore?, String?) {
        let makeStore = makeStore
        let now = now
        let loadOwnInitials = loadOwnInitials
        return await Task.detached { () -> (StoryStore?, String?) in
            guard let store = try? makeStore() else { return (nil, nil) }
            _ = try? store.deleteExpired(now: now())
            return (store, loadOwnInitials())
        }.value
    }

    /// A purge invalidates presentation even when SQLite emitted no change.
    private func applyPurged(_ opened: (StoryStore?, String?)) {
        revision += 1
        if let initials = opened.1, !initials.isEmpty {
            ownInitials = initials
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
