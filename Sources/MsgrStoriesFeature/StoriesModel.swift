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
    /// MSGR-23.24-IOS: the account's profile-picture JPEG as of the last appearance (nil: none, so the own viewer's
    /// tile draws `ownInitials`). The shell reads it from the local profile; this module never touches `ProfileStore`.
    public private(set) var ownAvatar: Data?
    public private(set) var revision = 0
    @ObservationIgnored private let makeStore: @Sendable () throws -> StoryStore
    @ObservationIgnored private let now: @Sendable () -> Int64
    @ObservationIgnored private let loadOwnInitials: @Sendable () -> String?
    @ObservationIgnored private let loadOwnAvatar: @Sendable () -> Data?
    @ObservationIgnored private let observe: @MainActor (StoryStore) -> AsyncThrowingStream<[StoryListRow], any Error>
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    /// MSGR-23.17-IOS: the account's own posted stories as last observed (oldest first, unexpired when read); the My
    /// story card reads `ownStory`, which re-filters them by the clock on every render.
    public private(set) var ownStories: [OwnStory] = []
    @ObservationIgnored private let observeOwn: @MainActor (StoryStore) -> AsyncThrowingStream<[OwnStory], any Error>
    @ObservationIgnored private var ownObservation: Task<Void, Never>?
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
        loadOwnAvatar: @escaping @Sendable () -> Data? = { nil },
        observe: @escaping @MainActor (StoryStore) -> AsyncThrowingStream<[StoryListRow], any Error> = { $0.updates() },
        observeOwn: @escaping @MainActor (StoryStore) -> AsyncThrowingStream<[OwnStory], any Error> = {
            $0.ownUpdates()
        },
        viewerSeams: StoryViewerSeams = .unavailable,
        composerSeams: StoryComposeSeams = .unavailable
    ) {
        self.makeStore = makeStore
        self.ownInitials = ownInitials
        self.now = now
        self.loadOwnInitials = loadOwnInitials
        self.loadOwnAvatar = loadOwnAvatar
        self.observe = observe
        self.observeOwn = observeOwn
        self.viewerSeams = viewerSeams
        self.composerSeams = composerSeams
    }

    /// New text story and the My story card open the composer on its Text tab; New photo story (MSGR-23.9-IOS) on its
    /// Photo tab. Once: a second tap is ignored.
    public func openComposer(on tab: StoryComposerTab = .text) {
        guard composer == nil, viewer == nil else { return }
        composer = makeComposer(on: tab) { [weak self] in self?.composer = nil }
    }

    /// Builds a composer with this account's Stories settings and destinations.
    public func makeComposer(
        on tab: StoryComposerTab, onClose: @escaping @MainActor () -> Void
    ) -> StoryComposerModel {
        let opened = StoryComposerModel(seams: composerSeams, initialTab: tab, onClose: onClose)
        #if DEBUG
            opened.uiTestMediaSource = composerMediaSource
        #endif
        return opened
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
    /// now, so a story marked viewed while watching never reorders the rows still to come. Only the header's
    /// screenshot-warning flag follows the store while the viewer is open (MSGR-11.277-IOS, the observation below).
    public func openViewer(rowID: String) {
        let sections = sections
        let rows = (sections.new + sections.viewed).map {
            StoryViewerModel.Row(
                id: $0.id,
                name: $0.name,
                initials: $0.initials,
                tintIndex: $0.tintIndex,
                screenshotsAllowed: $0.screenshotsAllowed
            )
        }
        guard viewer == nil, composer == nil, let start = rows.firstIndex(where: { $0.id == rowID }) else { return }
        isViewerOnScreen = true
        viewer = StoryViewerModel(
            rows: rows, startRow: start, makeStore: makeStore, now: now, seams: viewerSeams,
            onDismiss: { [weak self] in self?.viewer = nil }
        )
    }

    /// MSGR-23.17-IOS: the account's own unexpired stories by the clock now, oldest first — the order a recipient
    /// plays them in. Empty means the My story card shows its plus and no ring.
    public var activeOwnStories: [OwnStory] {
        _ = revision
        let time = now()
        return ownStories.filter { $0.expiresAt > time }
    }

    /// The most recently posted own story still unexpired: the My story card's preview, or nil.
    public var ownStory: OwnStory? {
        activeOwnStories.last
    }

    /// MSGR-23.17-IOS: a tap on the My story card's image while an own story is active opens the viewer on the
    /// account's own stories only (`StoryStore.ownRowID`), from the first — oldest first, as a recipient sees them.
    /// Once, like `openViewer`; nothing when no own story is active.
    public func openOwnViewer() {
        guard viewer == nil, composer == nil, ownStory != nil else { return }
        let row = StoryViewerModel.Row(
            id: StoryStore.ownRowID, name: "My story", initials: ownInitials, tintIndex: 0, picture: ownAvatar
        )
        isViewerOnScreen = true
        viewer = StoryViewerModel(
            rows: [row], startRow: 0, makeStore: makeStore, now: now, seams: viewerSeams,
            onDismiss: { [weak self] in self?.viewer = nil }
        )
    }

    /// Whether the viewer's cover is on screen: set as it opens, cleared only once its dismissal finished (the
    /// cover's `onDismiss`), so the shell can wait before navigating elsewhere (Go to chat).
    public private(set) var isViewerOnScreen = false

    /// MSGR-23.17-IOS: the clock may have moved while the viewer was up (an own story expiring under it), so the tab
    /// re-reads it once the cover is gone, even when no sweep or database change follows.
    public func viewerDidDisappear() {
        isViewerOnScreen = false
        revision += 1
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
        guard let store = opened.store else { phase = .failed; return }
        observeOwnStories(store, token: token)
        let stream = observe(store)
        observation = Task { [weak self] in
            do {
                for try await rows in stream {
                    guard !Task.isCancelled, let self, generation == token else { return }
                    self.rows = rows
                    viewer?.applyScreenshotFlags(StoriesPresenter.screenshotFlags(rows))
                    phase = .ready
                }
            } catch {
                guard !Task.isCancelled, let self, generation == token else { return }
                rows = []
                phase = .failed
            }
        }
    }

    /// MSGR-23.17-IOS: the own stories' observation runs beside the list's and shares its generation. Its failure only
    /// drops the card back to its no-story state; it never fails the tab.
    private func observeOwnStories(_ store: StoryStore, token: UUID) {
        let stream = observeOwn(store)
        ownObservation = Task { [weak self] in
            do {
                for try await stories in stream {
                    guard !Task.isCancelled, let self, generation == token else { return }
                    ownStories = stories
                }
            } catch {
                guard !Task.isCancelled, let self, generation == token else { return }
                ownStories = []
            }
        }
    }

    /// What `openAndPurge` hands back: the store (nil when it did not open) and the own profile reads taken with it.
    private struct Opened: Sendable {
        let store: StoryStore?
        let initials: String?
        let avatar: Data?
    }

    /// Opens a store and purges expired stories off the main actor, reading the own initials and picture alongside.
    private func openAndPurge() async -> Opened {
        let makeStore = makeStore
        let now = now
        let loadOwnInitials = loadOwnInitials
        let loadOwnAvatar = loadOwnAvatar
        return await Task.detached { () -> Opened in
            guard let store = try? makeStore() else { return Opened(store: nil, initials: nil, avatar: nil) }
            _ = try? store.deleteExpired(now: now())
            return Opened(store: store, initials: loadOwnInitials(), avatar: loadOwnAvatar())
        }.value
    }

    /// A purge invalidates presentation even when SQLite emitted no change.
    private func applyPurged(_ opened: Opened) {
        revision += 1
        if let initials = opened.initials, !initials.isEmpty {
            ownInitials = initials
        }
        // MSGR-23.24-IOS: with the store open, no picture CLEARS one removed in Settings; a store that did not open
        // read nothing, so the last picture stays (the initials rule above).
        if opened.store != nil {
            ownAvatar = opened.avatar
        }
    }

    /// Drop the previous snapshot too: Privacy may clear the database while this observation is stopped.
    /// Reintroducing the tab must not briefly render rows from before the clear.
    public func stop() {
        generation = UUID()
        observation?.cancel()
        observation = nil
        ownObservation?.cancel()
        ownObservation = nil
        rows = []
        ownStories = []
        phase = .loading
    }

    /// An expiry sweep invalidates presentation even if physical deletion failed and SQLite emitted no change.
    public func refreshTime() {
        revision += 1
    }

    deinit {
        observation?.cancel()
        ownObservation?.cancel()
    }
}
