import Foundation
import MsgrCore
import MsgrDesign

/// Add members' copy (design/msgr/AddMembers.dc.html, MSGR-6.5-IOS), pure: every string the artboard spells is spelled
/// here once, and the same inputs always draw the same text.
public enum AddMembersPresenter {
    public static let title = "Add members"
    public static let backLabel = "Back to group info"
    public static let searchPlaceholder = "Search name or username"
    public static let recentTab = "Recent chats"
    public static let contactsTab = "Contacts"
    public static let tabsLabel = "Where to pick people from"
    public static let selectedLabel = "Selected people"
    public static let alreadyMember = "Already in this group"
    public static let inYourContacts = "In your contacts"
    public static let messagedToday = "Messaged today"
    public static let messagedYesterday = "Messaged yesterday"
    public static let messagedThisWeek = "Messaged this week"
    public static let messagedLastWeek = "Messaged last week"
    public static let messagedEarlier = "Messaged a while ago"
    public static let contactsFootnote = "Only contacts who use the app are shown. Your address book is matched on "
        + "this phone and never uploaded."
    public static let historyNote = "New members see messages from when they join, not earlier history."
    public static let selectPeople = "Select people to add"
    public static let confirmBody = "Everyone in the group will see that you added them."
    public static let confirmAdd = "Add to group"
    public static let cancel = "Cancel"
    public static let backToGroup = "Back to group"
    public static let addMore = "Add more people"
    public static let notAllowed = "Only admins can add members now"
    public static let failed = "Could not add people. Check your connection and try again."
    public static let retry = "Retry"
    public static let loadFailed = "Could not load people to add."
    public static let selected = "selected"
    public static let notSelected = "not selected"
    public static let findContacts = "Find contacts"
    public static let findContactsContinue = "Continue"
    public static let openSettings = "Open Settings"
    public static let findContactsExplanation = "See which of your contacts use msgr. Their numbers are scrambled on "
        + "this phone before anything is sent, and names never leave it."
    public static let contactsDenied = "msgr does not have access to your contacts. To find them, allow Contacts for "
        + "msgr in the Settings app."
    public static let contactsLimitedNoMatches = "None of the contacts you shared with msgr use it yet. You can share "
        + "more in the Settings app."
    public static let contactsSearching = "Looking for your contacts on msgr…"
    public static let contactsUnavailable = "Could not look for your contacts. Check your connection and try again."
    public static let tryAgain = "Try again"
    /// Find contacts' own wording (MsgrChatsFeature's FindContactsModel, which this module may not import).
    public static let contactsRateLimited = "msgr has looked up many numbers today. Try again later."

    /// "Tenants Union · 248 members" ("1 member" in the singular).
    public static func subtitle(groupName: String, memberCount: Int) -> String {
        "\(groupName) · \(memberCount == 1 ? "1 member" : "\(memberCount) members")"
    }

    /// The bottom button: "Select people to add" (none), "Add 1 person", "Add N people".
    public static func addLabel(count: Int) -> String {
        switch count {
        case 0: selectPeople
        case 1: "Add 1 person"
        default: "Add \(count) people"
        }
    }

    /// The done state's title: "1 person added", "N people added".
    public static func doneTitle(count: Int) -> String {
        count == 1 ? "1 person added" : "\(count) people added"
    }

    /// The confirmation sheet's title: "Add Mara and Jonas to Tenants Union?".
    public static func confirmTitle(names: [String], groupName: String) -> String {
        "Add \(joinedFirstNames(names)) to \(groupName)?"
    }

    /// The done state's line: `The group now shows "You added Mara and Jonas".`
    public static func doneBody(names: [String]) -> String {
        "The group now shows \"\(systemRow(names: names))\"."
    }

    /// The group's system row for an add, as GroupManager writes it: "You added Mara and Jonas".
    public static func systemRow(names: [String]) -> String {
        "You added \(joinedFirstNames(names))"
    }

    /// A chip's button: "Remove Mara".
    public static func removeLabel(name: String) -> String {
        "Remove \(firstName(name))"
    }

    /// A chip's button for a person whose phone may allow screenshots: "Remove Mara, Allows screenshots" when it does.
    /// The Button's own label replaces the chip avatar's dot for VoiceOver, so the flag is read here (MSGR-33.7-IOS).
    public static func removeLabel(name: String, allowsScreenshots: Bool) -> String {
        let label = removeLabel(name: name)
        return allowsScreenshots ? "\(label), \(MsgrScreenshotWarningDot.label)" : label
    }

    /// What VoiceOver reads for a row's Button: the verification mark, then "Contact name, <name>, <line>", then
    /// ". Allows screenshots" for a flagged person (the Button's label replaces the avatar's dot; MSGR-33.7-IOS).
    public static func rowAccessibilityLabel(
        name: String,
        line: String,
        verified: Bool,
        allowsScreenshots: Bool
    ) -> String {
        let mark = verified ? "Safety number verified" : "No verification mark"
        let label = "\(mark). Contact name, \(rowLabel(name: name, line: line))"
        return allowsScreenshots ? "\(label). \(MsgrScreenshotWarningDot.label)" : label
    }

    /// The empty search result: `No one matches "zed"`.
    public static func noMatches(query: String) -> String {
        "No one matches \"\(query)\""
    }

    /// A first name: the first space-separated word after trimming whitespace and newlines, "Unknown" when blank.
    public static func firstName(_ name: String) -> String {
        GroupMemberNames.firstName(name)
    }

    /// First names joined like the design: "Mara", "Mara and Jonas", "Mara, Jonas and Dad".
    public static func joinedFirstNames(_ names: [String]) -> String {
        GroupMemberNames.joinedFirstNames(names)
    }

    /// Recent chats' line for a person last messaged at `lastMessagedAt` (ms-epoch), judged against `now` in
    /// `calendar`: today, yesterday, this week, last week, else a while ago.
    public static func recency(lastMessagedAt: Int64, now: Date, calendar: Calendar) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(lastMessagedAt) / 1000)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now) ?? now
        if calendar.isDate(date, inSameDayAs: now) {
            return messagedToday
        }
        if calendar.isDate(date, inSameDayAs: yesterday) {
            return messagedYesterday
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear), date < now {
            return messagedThisWeek
        }
        if calendar.isDate(date, equalTo: lastWeek, toGranularity: .weekOfYear) {
            return messagedLastWeek
        }
        return messagedEarlier
    }

    /// What VoiceOver reads for a row: "Mara Okafor, Messaged today".
    public static func rowLabel(name: String, line: String) -> String {
        "\(name), \(line)"
    }

    /// What the Find contacts state explains for `contacts` (nil when the matches are shown).
    public static func findContactsText(_ contacts: AddMemberContacts) -> String? {
        switch contacts {
        case .matched: nil
        case .notDetermined: findContactsExplanation
        case .denied: contactsDenied
        case .limitedNoMatches: contactsLimitedNoMatches
        case .searching: contactsSearching
        case .unavailable: contactsUnavailable
        case .rateLimited: contactsRateLimited
        }
    }
}
