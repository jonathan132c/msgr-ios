import Foundation
import GRDB
import MsgrCore

/// The account's own posted story as the My story card and its playback read it (MSGR-23.17-IOS). Local only and
/// carrying no aci: `preview` is the small re-encoded photo thumbnail recorded at post time (never the posted file),
/// nil for text and video stories. No log representation.
public struct OwnStory: Equatable, Sendable, Identifiable {
    public enum Kind: String, Equatable, Sendable {
        case text, photo, video
    }

    public let id: String
    public let kind: Kind
    public let body: String?
    public let background: String?
    public let font: String?
    public let caption: String?
    public let linkURL: String?
    public let preview: Data?
    public let timestamp: Int64
    public let expiresAt: Int64

    public init(
        id: String, kind: Kind, body: String? = nil, background: String? = nil, font: String? = nil,
        caption: String? = nil, linkURL: String? = nil, preview: Data? = nil, timestamp: Int64, expiresAt: Int64
    ) {
        self.id = id
        self.kind = kind
        self.body = body
        self.background = background
        self.font = font
        self.caption = caption
        self.linkURL = linkURL
        self.preview = preview
        self.timestamp = timestamp
        self.expiresAt = expiresAt
    }
}

/// What a successful post records (`StoryStore.recordOwnPost`): the text story's body / background / font / link, or
/// the media story's kind, caption and optional photo thumbnail.
public struct NewOwnStory: Equatable, Sendable {
    public let kind: OwnStory.Kind
    public let body: String?
    public let background: String?
    public let font: String?
    public let caption: String?
    public let linkURL: String?
    public let preview: Data?

    public init(
        kind: OwnStory.Kind, body: String? = nil, background: String? = nil, font: String? = nil,
        caption: String? = nil, linkURL: String? = nil, preview: Data? = nil
    ) {
        self.kind = kind
        self.body = body
        self.background = background
        self.font = font
        self.caption = caption
        self.linkURL = linkURL
        self.preview = preview
    }
}

public extension StoryStore {
    /// The story viewer's row id for the account's own stories (`viewerItems(rowID:)`). It can never collide with a
    /// received row (`direct-…` / `group-…`), and own stories never appear in `snapshot` / `updates`.
    static let ownRowID = "own"

    /// Records one successful own post at `timestamp`, expiring `StoryRules.lifetimeMilliseconds` later. The shell
    /// calls this ONLY after the send returned; nothing here reaches the network.
    @discardableResult
    func recordOwnPost(_ story: NewOwnStory, at timestamp: Int64) throws(MsgrStorageError) -> OwnStory {
        let expiresAt = timestamp.addingReportingOverflow(StoryRules.lifetimeMilliseconds)
        guard !expiresAt.overflow else { throw .writeFailed }
        let recorded = OwnStory(
            id: UUID().uuidString.lowercased(), kind: story.kind, body: story.body, background: story.background,
            font: story.font, caption: story.caption, linkURL: story.linkURL, preview: story.preview,
            timestamp: timestamp, expiresAt: expiresAt.partialValue
        )
        do {
            try database.queue.write { db in
                try db.execute(sql: """
                INSERT INTO own_stories (id, kind, body, background, font, caption, link_url, preview, timestamp,
                                         expires_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    recorded.id, recorded.kind.rawValue, recorded.body, recorded.background, recorded.font,
                    recorded.caption, recorded.linkURL, recorded.preview, recorded.timestamp, recorded.expiresAt,
                ])
            }
        } catch { throw .writeFailed }
        return recorded
    }

    /// The own stories still unexpired at `now()`, oldest first (equal times in posting order) — the order a recipient
    /// plays them in. Empty while Stories is turned off, like every other story read.
    func ownStories() throws(MsgrStorageError) -> [OwnStory] {
        try read { try Self.fetchOwn($0, now: now()) }
    }

    /// Every committed own post, expiry sweep and Stories clear reaches this stream; the card re-filters by the clock
    /// on every render, so an expiry with no database change still drops the story.
    func ownUpdates() -> AsyncThrowingStream<[OwnStory], any Error> {
        let now = now
        let observation = ValueObservation.tracking { db in try Self.fetchOwn(db, now: now()) }.removeDuplicates()
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: database.queue, scheduling: .async(onQueue: observationQueue),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { continuation.yield($0) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}

extension StoryStore {
    static func fetchOwn(_ db: Database, now: Int64) throws -> [OwnStory] {
        try Row.fetchAll(db, sql: """
        SELECT * FROM own_stories
        WHERE expires_at > ? AND (SELECT stories FROM preferences WHERE id = 1) = 1
        ORDER BY timestamp, rowid
        """, arguments: [now]).compactMap { row in
            guard let kind = OwnStory.Kind(rawValue: row["kind"]) else { return nil }
            return OwnStory(
                id: row["id"], kind: kind, body: row["body"], background: row["background"], font: row["font"],
                caption: row["caption"], linkURL: row["link_url"], preview: row["preview"],
                timestamp: row["timestamp"], expiresAt: row["expires_at"]
            )
        }
    }

    /// The own stories as the viewer plays them: no aci (nothing to reply to, no chat to go to) and already viewed, so
    /// playback starts at the first story and never writes viewed state. A media story shows its caption, or its kind.
    static func ownViewerItems(_ db: Database, now: Int64) throws -> [StoryViewerItem] {
        try fetchOwn(db, now: now).map { story in
            let body: String? = switch story.kind {
            case .text: story.body
            case .photo: story.caption ?? "Photo"
            case .video: story.caption ?? "Video"
            }
            return StoryViewerItem(
                authorAci: "", timestamp: story.timestamp, body: body,
                background: story.kind == .text ? story.background : nil,
                font: story.kind == .text ? story.font : nil, linkURL: story.linkURL, expiresAt: story.expiresAt,
                viewed: true
            )
        }
    }
}
