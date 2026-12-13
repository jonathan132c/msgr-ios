import Foundation

/// Decrypted story content. `attachmentJSON` contains only the validated remote pointer, never local file data.
public struct NewStory: Equatable, Sendable {
    public let timestamp: Int64
    public let groupId: String?
    public let body: String?
    public let background: String?
    public let font: String?
    public let attachmentJSON: String?
    public let caption: String?
    public let linkURL: String?

    public init(
        timestamp: Int64, groupId: String? = nil, body: String? = nil,
        background: String? = nil, font: String? = nil, attachmentJSON: String? = nil,
        caption: String? = nil, linkURL: String? = nil
    ) {
        self.timestamp = timestamp
        self.groupId = groupId?.lowercased()
        self.body = body
        self.background = background
        self.font = font
        self.attachmentJSON = attachmentJSON
        self.caption = caption
        self.linkURL = linkURL
    }
}

/// One persisted row, exposed for local receipt/viewer consumers only; no log representation.
public struct StoryRecord: Equatable, Sendable {
    public let authorAci: String
    public let content: NewStory
    public let receivedAt: Int64
    public let expiresAt: Int64
    public let viewed: Bool
}

/// The list carries no aci, content, pointer or key. Individual updates keep expiry/counting precise.
public struct StoryUpdate: Equatable, Sendable {
    public let timestamp: Int64
    public let expiresAt: Int64
    public let viewed: Bool

    public init(timestamp: Int64, expiresAt: Int64, viewed: Bool) {
        self.timestamp = timestamp
        self.expiresAt = expiresAt
        self.viewed = viewed
    }
}

/// One author's direct stories, or all current stories in one group, using an opaque local conversation handle.
public struct StoryListRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let isGroup: Bool
    public let tintIndex: Int
    public let updates: [StoryUpdate]
    /// A direct author's stored screenshot flag opened to true (MSGR-33.7-IOS, `peer_profiles.screenshots_allowed`):
    /// the row's avatar carries the warning dot. Always false for a group row.
    public let allowsScreenshots: Bool

    public init(
        id: String,
        name: String,
        isGroup: Bool,
        tintIndex: Int,
        updates: [StoryUpdate],
        allowsScreenshots: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isGroup = isGroup
        self.tintIndex = tintIndex
        self.updates = updates
        self.allowsScreenshots = allowsScreenshots
    }
}
