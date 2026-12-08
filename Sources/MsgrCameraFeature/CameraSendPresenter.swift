/// Every string the review-and-send screen shows or speaks (MSGR-31.14-IOS, design/msgr/CameraSend.dc.html). Pure, so
/// CameraSendPresenterTests pins each one.
public enum CameraSendPresenter {
    // MARK: Top row and options

    /// Back's label: it discards the capture and returns to the camera (`aria-label="Retake"`).
    public static let backLabel = "Retake"
    public static let closeLabel = "Close camera"
    /// The edit toolbar's slot (MSGR-31.8-IOS fills it).
    public static let editToolbarLabel = "Edit"
    public static let messagePlaceholder = "Add a message…"
    public static let messageLabel = "Message"

    /// The View once option's glyph (`1`) and its accessibility label (`onceLabel`), MSGR-31.15-IOS.
    public static let viewOnceGlyph = "1"

    public static func viewOnceLabel(on: Bool) -> String {
        on ? "View once on" : "View once off"
    }

    /// The HD option's text (`HD`) and its accessibility label (`hdLabel`), MSGR-31.6-IOS.
    public static let hdGlyph = "HD"

    public static func hdLabel(on: Bool) -> String {
        on ? "High quality on" : "High quality off"
    }

    // MARK: Sheet

    public static let sheetTitle = "Send to"
    /// The sheet note while View once is off.
    public static let locationNote = "Location data is removed"
    /// The sheet note while View once is on (`onceNote`).
    public static let viewOnceNote = "View once: not available for stories"

    /// The sheet note for the View once state.
    public static func note(viewOnce: Bool) -> String {
        viewOnce ? viewOnceNote : locationNote
    }

    public static let searchPlaceholder = "Search chats and contacts"
    public static let myStoryTitle = "My story"
    public static let myStorySubtitle = "Visible for 24 hours"
    /// My story's subtitle while View once is on (the row is greyed out and cannot be picked).
    public static let myStoryViewOnceSubtitle = "Not available for view-once"

    /// My story's subtitle for the View once state.
    public static func myStoryRowSubtitle(viewOnce: Bool) -> String {
        viewOnce ? myStoryViewOnceSubtitle : myStorySubtitle
    }

    /// My story's avatar initials (`'ME'`).
    public static let myStoryInitials = "ME"
    public static let chatSubtitle = "Chat"

    /// MSGR-11.223-IOS: shown under My story while the chats could not be read, so a failed read never looks like
    /// having no chats; Retry reads them again.
    public static let recipientsUnavailable = "Couldn't load your chats."
    public static let recipientsRetry = "Retry"

    /// A group row's subtitle, "Group · 248 members".
    public static func groupSubtitle(members: Int) -> String {
        members == 1 ? "Group · 1 member" : "Group · \(members) members"
    }

    /// A recipient row's subtitle.
    public static func subtitle(for recipient: CameraSendRecipient) -> String {
        recipient.groupMembers.map(groupSubtitle(members:)) ?? chatSubtitle
    }

    /// The Send button: "Choose who to send to" with nobody picked, "Send to N" otherwise (also its label).
    public static func sendLabel(count: Int) -> String {
        count == 0 ? "Choose who to send to" : "Send to \(count)"
    }

    // MARK: Discard

    /// Close / swipe down with an unsent capture asks this once.
    public static func discardTitle(kind: CameraCaptureKind) -> String {
        switch kind {
        case .photo: "Discard photo?"
        case .video: "Discard video?"
        }
    }

    public static let discard = "Discard"
    public static let keepEditing = "Keep editing"

    // MARK: Capture

    public static func captureLabel(kind: CameraCaptureKind) -> String {
        switch kind {
        case .photo: "Captured photo"
        case .video: "Captured video"
        }
    }

    /// The clip's accessibility value: it always plays muted, in a loop.
    public static let videoPlaybackValue = "muted, looping"
}
