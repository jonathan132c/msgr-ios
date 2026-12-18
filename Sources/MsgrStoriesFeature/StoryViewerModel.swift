import Foundation
import MsgrDesign
import MsgrStorage
import Observation

/// The full-screen story viewer's state (MSGR-23.12-IOS). Every time — the bar, the 5 s advance, the expiry re-check,
/// the subtitle's age — reads the ONE injected `now`, which the view samples with `tick()`. Viewing marks a story
/// viewed locally (`StoryStore.markViewed`) and sends nothing; only an explicit Send or React (MSGR-23.6-IOS,
/// StoryViewerModel+Reply) reaches the author, through the seams, as one 1:1 document.
///
/// The rows are the Stories tab's order snapshotted when the viewer opened (New, then Viewed): a row's stories play
/// oldest first from its first unviewed one (its first when all are viewed); after a row's last story the next row
/// opens, and after the last row the viewer dismisses. Only the header's screenshot-warning flag follows the store
/// while the viewer is open (MSGR-11.277-IOS, `applyScreenshotFlags`); the order never changes.
@MainActor
@Observable
public final class StoryViewerModel: Identifiable {
    public nonisolated let id = UUID()
    public let rows: [Row]
    /// MSGR-11.277-IOS: the stored screenshot flag per row id as last observed (see `row`, `applyScreenshotFlags`).
    public internal(set) var liveScreenshotsAllowed: [String: Bool] = [:]
    public private(set) var rowIndex: Int
    public private(set) var items: [StoryViewerItem] = []
    public private(set) var index = 0
    public private(set) var media: Media = .none
    public private(set) var isPaused = false
    public private(set) var isHeld = false
    public private(set) var isConfirmingLink = false
    public private(set) var isLoadingRow = false
    public private(set) var isDismissed = false
    public internal(set) var isReplyFocused = false
    public var replyText = ""
    public internal(set) var isSendingReply = false
    /// The current bar's fill, 0…1, as of the last `tick()`.
    public private(set) var progress: Double = 0
    /// The current video's length once its player knows it.
    public private(set) var videoMilliseconds: Int64?
    public private(set) var videoPlayback: VideoPlayback?
    /// Reduce Motion: the current bar is drawn half filled and nothing advances on its own.
    public var reducesMotion = false

    @ObservationIgnored let seams: StoryViewerSeams
    @ObservationIgnored let now: @Sendable () -> Int64
    @ObservationIgnored private let makeStore: @Sendable () throws -> StoryStore
    @ObservationIgnored private let onDismiss: @MainActor () -> Void
    @ObservationIgnored private var store: StoryStore?
    @ObservationIgnored private var accumulated: Int64 = 0
    @ObservationIgnored private var resumedAt: Int64 = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var kinds: [StoryKindKey: StoryViewerPresenter.Kind] = [:]
    @ObservationIgnored private(set) var rowLoad: Task<Void, Never>?
    @ObservationIgnored private(set) var mediaLoad: Task<Void, Never>?
    @ObservationIgnored private(set) var viewedWrite: Task<Void, Never>?

    public init(
        rows: [Row],
        startRow: Int,
        makeStore: @escaping @Sendable () throws -> StoryStore,
        now: @escaping @Sendable () -> Int64,
        seams: StoryViewerSeams = .unavailable,
        onDismiss: @escaping @MainActor () -> Void = {}
    ) {
        self.rows = rows
        rowIndex = min(max(0, startRow), max(0, rows.count - 1))
        self.makeStore = makeStore
        self.now = now
        self.seams = seams
        self.onDismiss = onDismiss
    }

    // MARK: Reading

    public var current: StoryViewerItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    public var subtitle: String {
        guard let current else { return "" }
        return StoryViewerPresenter.subtitle(
            timestamp: current.timestamp, now: now(), index: index, count: items.count
        )
    }

    /// The fill the current bar draws: half under Reduce Motion, else the measured progress.
    public var displayedProgress: Double {
        reducesMotion ? MsgrStoryViewerMetric.reducedMotionFill : progress
    }

    /// Whether the current story's time runs: shown, not paused, held or replied to, not waiting for its file or row.
    public var isRunning: Bool {
        !isPaused && !isHeld && !isConfirmingLink && !isReplyFocused && !isDismissed && !isLoadingRow
            && current != nil && media != .loading
    }

    /// The current story's length: a video's own once known, 5 s for text, photos and failed media.
    var duration: Int64? {
        guard let current else { return nil }
        if kind(of: current) == .video, case .ready = media {
            return videoMilliseconds
        }
        return MsgrStoryViewerMetric.storyMilliseconds
    }

    // MARK: Lifecycle

    /// Opens the starting row at its first unviewed story. Only the first call does anything.
    public func start() {
        guard !started else { return }
        started = true
        loadRow(rowIndex, startAtLast: false)
    }

    /// Re-reads the clock: drops expired stories (skipping the shown one if it expired), refreshes the bar and
    /// advances once the current story's time is up — unless reduced motion holds every story where it is.
    public func tick() {
        guard !isDismissed, !isLoadingRow, let shown = current else { return }
        let time = now()
        let alive = items.filter { $0.expiresAt > time }
        if alive.count != items.count {
            items = alive
            if shown.expiresAt <= time {
                if let later = alive.firstIndex(where: { $0.timestamp > shown.timestamp }) {
                    show(later)
                } else {
                    advanceRow()
                }
                return
            }
            index = alive.firstIndex {
                if let id = shown.ownStoryID {
                    return $0.ownStoryID == id
                }
                return $0.timestamp == shown.timestamp && $0.authorAci == shown.authorAci
            } ?? 0
        }
        let elapsed = accumulated + (isRunning ? max(0, time - resumedAt) : 0)
        guard let duration, duration > 0 else {
            progress = 0
            return
        }
        progress = min(1, Double(elapsed) / Double(duration))
        if !reducesMotion, isRunning, elapsed >= duration {
            next()
        }
    }

    // MARK: Navigation

    public func next() {
        guard !isDismissed, !isLoadingRow else { return }
        if index + 1 < items.count {
            show(index + 1)
        } else {
            advanceRow()
        }
    }

    public func previous() {
        guard !isDismissed, !isLoadingRow else { return }
        if index > 0 {
            show(index - 1)
        } else if rowIndex > 0 {
            loadRow(rowIndex - 1, startAtLast: true)
        } else {
            show(0)
        }
    }

    public func dismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        generation += 1
        rowLoad?.cancel()
        mediaLoad?.cancel()
        releaseMedia()
        onDismiss()
    }

    // MARK: Internals

    /// Folds the running time into `accumulated` when `change` stops the clock, and restarts it when it resumes.
    func changeRunning(_ change: () -> Void) {
        let time = now()
        let wasRunning = isRunning
        change()
        if wasRunning, !isRunning {
            accumulated += max(0, time - resumedAt)
        } else if !wasRunning, isRunning {
            resumedAt = time
        }
    }

    private func show(_ position: Int) {
        guard items.indices.contains(position) else { return }
        releaseMedia()
        index = position
        accumulated = 0
        progress = 0
        videoMilliseconds = nil
        videoPlayback = nil
        resumedAt = now()
        let item = items[position]
        markViewed(position)
        if item.ownKind == .photo, let id = item.ownStoryID {
            let store = store
            loadMedia {
                let data = try await Task.detached { try store?.ownPhoto(id: id) }.value
                guard let data else { throw StoryMediaFailure.localPhoto }
                return .localPhoto(data)
            }
        } else if item.ownKind == .video, let id = item.ownStoryID {
            loadMedia { [seams] in try await .ready(seams.loadOwnVideo(id)) }
        } else if let pointer = item.attachmentJSON {
            let request = StoryMediaRequest(authorAci: item.authorAci, timestamp: item.timestamp, pointerJSON: pointer)
            loadMedia { [seams] in try await .ready(seams.loadMedia(request)) }
        }
    }

    private func loadMedia(_ load: @escaping @Sendable () async throws -> Media) {
        changeRunning { media = .loading }
        let token = generation
        let seams = seams
        mediaLoad = Task { [weak self] in
            let result: Media
            do {
                result = try await load()
            } catch {
                result = .failed(error as? StoryMediaFailure ?? .download)
            }
            guard let self, generation == token, !isDismissed else {
                if case let .ready(url) = result {
                    seams.releaseMedia(url)
                }
                return
            }
            changeRunning { media = result }
        }
    }

    private func releaseMedia() {
        if case let .ready(url) = media {
            seams.releaseMedia(url)
        }
        generation += 1
        mediaLoad?.cancel()
        media = .none
    }

    private func markViewed(_ position: Int) {
        guard !items[position].viewed else { return }
        items[position].viewed = true
        let item = items[position]
        let store = store
        viewedWrite = Task.detached {
            try? store?.markViewed(authorAci: item.authorAci, timestamp: item.timestamp)
        }
    }

    private func advanceRow() {
        if rowIndex + 1 < rows.count {
            loadRow(rowIndex + 1, startAtLast: false)
        } else {
            dismiss()
        }
    }

    /// Reads row `target` off the main actor and shows its first unviewed story (or its last, going back). A row
    /// whose stories all expired meanwhile is skipped in the same direction; running off either end dismisses.
    private func loadRow(_ target: Int, startAtLast: Bool) {
        guard rows.indices.contains(target) else {
            dismiss()
            return
        }
        releaseMedia()
        changeRunning { isLoadingRow = true }
        // The header draws `row` at once: drop the old row's stories so no author's name sits over another's story.
        items = []
        index = 0
        rowIndex = target
        let token = generation
        let rowID = rows[target].id
        let makeStore = makeStore
        let existing = store
        rowLoad = Task { [weak self] in
            let (opened, loaded) = await Task.detached { () -> (StoryStore?, [StoryViewerItem]) in
                guard let store = existing ?? (try? makeStore()) else { return (nil, []) }
                return (store, (try? store.viewerItems(rowID: rowID)) ?? [])
            }.value
            guard let self, generation == token, !isDismissed else { return }
            store = opened ?? store
            items = loaded.filter { $0.expiresAt > now() }
            changeRunning { isLoadingRow = false }
            guard !items.isEmpty else {
                if startAtLast, target > 0 {
                    loadRow(target - 1, startAtLast: true)
                } else if !startAtLast {
                    advanceRow()
                } else {
                    dismiss()
                }
                return
            }
            show(startAtLast ? items.count - 1 : items.firstIndex { !$0.viewed } ?? 0)
        }
    }
}

// MARK: - Pacing

public extension StoryViewerModel {
    static let runningTickInterval = Duration.milliseconds(33)
    static let idleTickInterval = Duration.milliseconds(250)

    /// How often the view samples the clock: every frame-ish while the bar moves, far less while nothing advances
    /// (paused, held, loading, confirming a link, Reduce Motion) — still often enough for the expiry re-check.
    var tickInterval: Duration {
        isRunning && !reducesMotion ? Self.runningTickInterval : Self.idleTickInterval
    }

    /// What `item` shows, parsed from its pointer once per story and then remembered: the tick loop and every render
    /// ask for it, and the pointer never changes.
    func kind(of item: StoryViewerItem) -> StoryViewerPresenter.Kind {
        if item.ownStoryID != nil {
            return StoryViewerPresenter.kind(of: item)
        }
        let key = StoryKindKey(authorAci: item.authorAci, timestamp: item.timestamp)
        if let known = kinds[key] {
            return known
        }
        let kind = StoryViewerPresenter.kind(of: item)
        kinds[key] = kind
        return kind
    }
}

// MARK: - Controls

public extension StoryViewerModel {
    /// The header's Pause / Play: an explicit stop that holds the bar until Play.
    func togglePause() {
        changeRunning { isPaused.toggle() }
    }

    /// A long press holds the story until it is released.
    func setHeld(_ held: Bool) {
        changeRunning { isHeld = held }
    }

    /// The link chip's confirmation holds the story while it is up.
    func setConfirmingLink(_ confirming: Bool) {
        changeRunning { isConfirmingLink = confirming }
    }

    /// Opens the prompted chip URL once confirmed, https-only, never re-read from the current story (MSGR-11.173-IOS).
    func openLink(_ url: URL) {
        setConfirmingLink(false)
        guard StoryViewerPresenter.isOpenable(url) else { return }
        seams.openExternalURL(url)
    }

    /// More options › Go to chat: closes the viewer and opens the author's 1:1 conversation.
    func goToChat() {
        guard !isOwn, let author = current?.authorAci else { return }
        dismiss()
        seams.goToChat(author)
    }

    /// The video stage reports its length once the asset loaded.
    func reportVideoDuration(milliseconds: Int64) {
        guard milliseconds > 0 else { return }
        videoMilliseconds = milliseconds
    }

    func reportVideoPlayback(rate: Float, isMuted: Bool) {
        videoPlayback = VideoPlayback(rate: rate, isMuted: isMuted)
    }
}

// MARK: - Values

public extension StoryViewerModel {
    /// The current media, either an owned photo's bytes or a received file.
    enum Media: Equatable, Sendable {
        case none
        case loading
        case ready(URL)
        case localPhoto(Data)
        case failed(StoryMediaFailure)
    }

    /// What the video stage reports back about its player.
    struct VideoPlayback: Equatable, Sendable {
        public let rate: Float
        public let isMuted: Bool
    }
}
