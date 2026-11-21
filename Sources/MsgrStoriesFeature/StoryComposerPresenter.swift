import Foundation

/// Every string of the text-story composer (design/msgr/StoryCompose.dc.html, MSGR-23.14-IOS) and the vocabulary its
/// controls expose to VoiceOver and UI tests.
enum StoryComposerPresenter {
    static let cancel = "Cancel"
    static let textTab = "Text"
    static let placeholder = "Type something"
    static let canvas = "Story text"
    static let canvasBackground = "Story background"
    static let fontStyle = "Font style"
    static let fontGlyph = "Aa"
    static let addLink = "Add link"
    static let backgrounds = "Background colour"
    static let sendTo = "Send to"
    static let myStory = "My story"
    static let myStorySubtitle = "Everyone you have a chat with"
    static let footer = "Visible for 24 hours. Viewers can reply privately."
    static let post = "Post"
    static let posting = "Posting…"
    static let postFailed = "Couldn't post. Check your connection."
    static let discardTitle = "Discard this story?"
    static let discard = "Discard"
    static let keepEditing = "Keep editing"
    static let linkTitle = "Add link"
    static let linkPrompt = "https://"
    static let linkAdd = "Add"
    static let linkInsecure = "Use an https link"

    /// The six backgrounds in the artboard's order, with their names: wire id → name.
    static let swatches: [(id: String, name: String)] = [
        ("#3E6B14", "Moss"), ("#1F5F8B", "Ocean"), ("#6B3FA0", "Plum"),
        ("#B4532A", "Clay"), ("#1C2226", "Ink"), ("#A8325E", "Rose"),
    ]

    /// A group row's subtitle (MSGR-23.15-IOS): "Group story · 5 members" ("1 member" for one).
    static func groupSubtitle(memberCount: Int) -> String {
        "Group story · \(memberCount == 1 ? "1 member" : "\(memberCount) members")"
    }

    /// A group row's identifier: `story-composer-audience-group-<group id>`.
    static func groupIdentifier(_ groupID: String) -> String {
        "story-composer-audience-group-\(groupID)"
    }

    // MARK: MSGR-23.16-IOS: custom lists

    static let newList = "New custom list"
    static let newListSubtitle = "Choose exactly who sees it"
    static let listNameLabel = "List name"
    static let listNamePlaceholder = "Close friends"
    static let listPeople = "People"
    static let listSave = "Save"
    static let listNoPeople = "No one to add yet. Stories reach people you have a chat with."
    static let listSaveFailed = "Couldn't save this list."

    /// A custom list row's subtitle: "Custom list · 2 people" ("1 person" for one).
    static func listSubtitle(memberCount: Int) -> String {
        "Custom list · \(memberCount == 1 ? "1 person" : "\(memberCount) people")"
    }

    /// A custom list row's identifier: `story-composer-audience-list-<list id>`.
    static func listIdentifier(_ listID: String) -> String {
        "story-composer-audience-list-\(listID)"
    }

    /// The chip's text: the link without its scheme.
    static func linkChip(_ link: String) -> String {
        link.hasPrefix("https://") ? String(link.dropFirst("https://".count)) : link
    }
}
