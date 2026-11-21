import Foundation
import MsgrStorage

/// Who a story goes to (the Send to card): My story (MSGR-23.14-IOS), one group (MSGR-23.15-IOS), named by its group
/// id, or one custom list (MSGR-23.16-IOS), named by its local list id.
public enum StoryAudience: Equatable, Hashable, Sendable {
    /// Everyone you have a chat with.
    case myStory
    /// One group, by its server id.
    case group(id: String)
    /// One custom list, by its local id (`StoryListAudience.id`).
    case list(id: String)
}

/// One person the custom-list editor offers (MSGR-23.16-IOS): an opaque handle the shell minted and the name to show.
/// No aci crosses into MsgrStoriesFeature; the shell resolves handles back only when the list is saved.
public struct StoryListPerson: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What the composer asks the shell to post (MSGR-23.14-IOS): the text story's wire values, unvalidated here beyond
/// the composer's own rules — the send path re-validates them (`ContentDocument.Story`) — and its audience.
public struct StoryComposePayload: Equatable, Sendable {
    public let body: String
    /// A `StoryRules.backgrounds` wire id, e.g. `#3E6B14`.
    public let background: String
    /// A `StoryRules.fonts` wire id: `display`, `body` or `mono`.
    public let font: String
    /// An https link, or nil.
    public let link: String?
    /// The Send to card's selection; My story unless a group or a custom list was chosen.
    public let audience: StoryAudience

    public init(body: String, background: String, font: String, link: String?, audience: StoryAudience = .myStory) {
        self.body = body
        self.background = background
        self.font = font
        self.link = link
        self.audience = audience
    }
}

/// Why a post did not go out: the composer keeps its content and says "Couldn't post. Check your connection."
public enum StoryPostFailure: Error, Equatable, Sendable {
    case unavailable
}

/// The composer's only way out of MsgrStoriesFeature, filled by the shell (the `StoryViewerSeams` precedent): this
/// module never imports MsgrAPI or MsgrProtocol, so it cannot reach the network itself. `post` returns only after every
/// recipient accepted the story and throws otherwise. `groups` (MSGR-23.15-IOS) answers the groups a story can go to as
/// plain values — id, name, member count — from the local store; it never reaches the network. MSGR-23.16-IOS adds the
/// custom lists the same way: `lists` answers the stored lists, `listPeople` the people a list can hold (opaque handles
/// and names only), and `createList` stores a named list of chosen handles and answers it.
public struct StoryComposeSeams: Sendable {
    public var post: @Sendable (StoryComposePayload) async throws -> Void
    public var groups: @Sendable () async throws -> [StoryGroupAudience]
    public var lists: @Sendable () async throws -> [StoryListAudience]
    public var listPeople: @Sendable () async throws -> [StoryListPerson]
    public var createList: @Sendable (_ name: String, _ people: [String]) async throws -> StoryListAudience

    public init(
        post: @escaping @Sendable (StoryComposePayload) async throws -> Void,
        groups: @escaping @Sendable () async throws -> [StoryGroupAudience] = { [] },
        lists: @escaping @Sendable () async throws -> [StoryListAudience] = { [] },
        listPeople: @escaping @Sendable () async throws -> [StoryListPerson] = { [] },
        createList: @escaping @Sendable (String, [String]) async throws -> StoryListAudience = { _, _ in
            throw StoryPostFailure.unavailable
        }
    ) {
        self.post = post
        self.groups = groups
        self.lists = lists
        self.listPeople = listPeople
        self.createList = createList
    }

    /// No shell: nothing is ever posted.
    public static let unavailable = StoryComposeSeams { _ in throw StoryPostFailure.unavailable }
}
