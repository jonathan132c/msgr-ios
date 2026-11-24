import Foundation

/// Every string of the story composer (design/msgr/StoryCompose.dc.html, MSGR-23.14-IOS; Photo / Video, MSGR-23.9-IOS)
/// and the vocabulary its controls expose to VoiceOver and UI tests.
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

    /// Post's title AND its accessibility label (MSGR-11.174-IOS): "Posting…" while a post is in flight, so VoiceOver
    /// hears what the button shows.
    static func postButtonLabel(isPosting: Bool) -> String {
        isPosting ? posting : post
    }

    /// The canvas background's spoken value (MSGR-11.174-IOS): its swatch name ("Moss"), never the wire id; an id
    /// outside the table is read as it is.
    static func backgroundName(_ id: String) -> String {
        swatches.first { $0.id == id }?.name ?? id
    }

    /// Font style's spoken value (MSGR-11.174-IOS): "Display" / "Body" / "Mono" for the story font wire ids; an id
    /// outside them is read as it is.
    static func fontName(_ id: String) -> String {
        switch id {
        case "display": "Display"
        case "body": "Body"
        case "mono": "Mono"
        default: id
        }
    }

    /// A group row's subtitle (MSGR-23.15-IOS): "Group story · 5 members" ("1 member" for one).
    static func groupSubtitle(memberCount: Int) -> String {
        "Group story · \(memberCount == 1 ? "1 member" : "\(memberCount) members")"
    }

    /// A group row's identifier: `story-composer-audience-group-<group id>`.
    static func groupIdentifier(_ groupID: String) -> String {
        "story-composer-audience-group-\(groupID)"
    }

    /// The Send to card's line when the group read failed (MSGR-11.175-IOS), so it never looks like no groups.
    static let groupsUnavailable = "Couldn't load your groups."
    /// The button beside `groupsUnavailable` that reads the groups again.
    static let groupsRetry = "Retry"

    // MARK: MSGR-23.16-IOS: custom lists

    static let newList = "New custom list"
    static let newListSubtitle = "Choose exactly who sees it"
    static let listNameLabel = "List name"
    static let listNamePlaceholder = "Close friends"
    static let listPeople = "People"
    static let listSave = "Save"
    static let listNoPeople = "No one to add yet. Stories reach people you have a chat with."
    static let listSaveFailed = "Couldn't save this list."
    /// The People card's line when the people read failed (MSGR-11.176-IOS), so it never reads as `listNoPeople`.
    static let listPeopleUnavailable = "Couldn't load people."
    /// The button beside `listPeopleUnavailable` that reads the people again.
    static let listPeopleRetry = "Retry"

    /// A custom list row's subtitle: "Custom list · 2 people" ("1 person" for one).
    static func listSubtitle(memberCount: Int) -> String {
        "Custom list · \(memberCount == 1 ? "1 person" : "\(memberCount) people")"
    }

    /// A custom list row's identifier: `story-composer-audience-list-<list id>`.
    static func listIdentifier(_ listID: String) -> String {
        "story-composer-audience-list-\(listID)"
    }

    // MARK: MSGR-23.9-IOS: photo and video stories

    static let photoTab = "Photo"
    static let videoTab = "Video"
    static let choosePhoto = "Choose a photo"
    static let chooseVideo = "Choose a video"
    static let changePhoto = "Change photo"
    static let changeVideo = "Change video"
    static let pickedPhoto = "Story photo"
    /// The picked photo's accessibility value once it is decoded and drawn.
    static let photoShown = "shown"
    static let videoPreview = "Story video"
    static let videoMuted = "muted"
    static let captionLabel = "Caption"
    static let captionPlaceholder = "Add a caption"
    static let videoTooLong = "Videos can be up to 30 seconds"
    static let mediaUnavailable = "Couldn't load that item. Try another."
    static let photoUndecodable = "Couldn't show that photo. Try another."
    static let mediaLoading = "Loading"

    /// A header segment's label.
    static func tabTitle(_ tab: StoryComposerTab) -> String {
        switch tab {
        case .text: textTab
        case .photo: photoTab
        case .video: videoTab
        }
    }

    /// A header segment's identifier: `story-composer-tab-text|photo|video`.
    static func tabIdentifier(_ tab: StoryComposerTab) -> String {
        "story-composer-tab-\(tab.rawValue)"
    }

    /// The chip's text: the link without its scheme.
    static func linkChip(_ link: String) -> String {
        link.hasPrefix("https://") ? String(link.dropFirst("https://".count)) : link
    }
}
