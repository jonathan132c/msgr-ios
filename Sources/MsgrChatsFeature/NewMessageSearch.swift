import Foundation
import MsgrCore
import MsgrDesign
import MsgrStorage

/// One row of the iPad New message sheet's contact list (MSGR-32.6-IOS): an accepted, unblocked direct conversation as
/// the sheet draws it. The name follows the chat row's rule (the trimmed title, else "Unknown", never an aci or a
/// number); `handle` is "@" + the username this device learned for them, nil when none.
public struct NewMessageContact: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let handle: String?
    public let initials: String
    public let tintIndex: Int
    /// MSGR-33.7-IOS: the peer's published "allows screenshots" flag; the row's tile draws the warning dot from it.
    public let screenshotsAllowed: Bool

    public init(record: NewMessageContactRecord) {
        screenshotsAllowed = record.screenshotsAllowed
        let trimmed = record.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = trimmed.isEmpty ? ChatRowPresenter.unknownName : trimmed
        let username = record.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        id = record.id
        self.name = name
        handle = username.isEmpty ? nil : "@" + username
        initials = AvatarMonogram.initials(for: name)
        tintIndex = AvatarMonogram.tintIndex(for: record.id, count: MsgrColor.avatarTints.count)
    }
}

/// The New message sheet's one model and copy owner (MSGR-32.6-IOS, design/msgr/iPadNewMessage.dc.html): the list the
/// query leaves, the section label, whether the action rows show and the empty-state text. Pure and synchronous, so
/// `swift test` proves the artboard's filter and its verbatim copy without a device.
///
/// The filter is the artboard's: a case- and diacritic-insensitive substring of the name or the username (the "@" is
/// not part of what is matched). No query lists every contact under "Contacts" with the action rows; any query hides
/// the action rows and relabels the section "Results".
public struct NewMessageSearch: Equatable, Sendable {
    public let contacts: [NewMessageContact]
    public let query: String

    public init(contacts: [NewMessageContact], query: String) {
        self.query = query
        let needle = Self.needle(query)
        self.contacts = needle.isEmpty ? contacts : contacts.filter { Self.matches($0, needle: needle) }
    }

    // MARK: Copy

    public static let title = "New message"
    public static let cancel = "Cancel"
    public static let searchPlaceholder = "Name, username or number"
    public static let newGroup = "New group"
    public static let findByUsername = "Find by username"
    public static let findByPhone = "Find by phone number"
    public static let contactsLabel = "Contacts"
    public static let resultsLabel = "Results"
    /// The ticket's sentence, verbatim (ASCII apostrophe).
    public static let noMatch =
        "No contacts match. Search by exact username to reach someone new; they'll get a message request."

    // MARK: State

    /// True for a blank or whitespace-only query.
    public var isQueryEmpty: Bool {
        Self.needle(query).isEmpty
    }

    /// The action rows (New group, Find by username, Find by phone number) show only while nothing is typed.
    public var showsActions: Bool {
        isQueryEmpty
    }

    /// "Contacts" with no query, "Results" with one.
    public var sectionTitle: String {
        isQueryEmpty ? Self.contactsLabel : Self.resultsLabel
    }

    /// The empty-state sentence, only while the list is empty.
    public var emptyText: String? {
        contacts.isEmpty ? Self.noMatch : nil
    }

    /// What Return looks up as an exact username: the trimmed query without a leading "@"; nil when blank.
    public var lookupName: String? {
        var name = Self.needle(query)
        if name.hasPrefix("@") {
            name.removeFirst()
        }
        return name.isEmpty ? nil : name
    }

    // MARK: Matching

    private static func needle(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ contact: NewMessageContact, needle: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if contact.name.range(of: needle, options: options) != nil {
            return true
        }
        guard let handle = contact.handle else { return false }
        return handle.dropFirst().range(of: needle, options: options) != nil
    }
}
