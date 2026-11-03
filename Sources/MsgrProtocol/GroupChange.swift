import Foundation
import MsgrStorage

/// One change to a group, applied by `GroupManager.update` as ONE `PATCH /groups/{id}`. Every field is optional; the
/// roster lists are acis (any case).
public struct GroupChange: Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var timerSeconds: Int?
    public var permissions: GroupPermissions?
    public var inviteLinkApproval: Bool?
    /// New members (added as `member`).
    public var addMembers: [String]
    /// Members (or pending joiners — Reject) to take off the roster. Removing an active member rotates the key.
    public var removeMembers: [String]
    /// Pending joiners an admin approves (`pending` -> `member`).
    public var approveMembers: [String]

    public init(
        name: String? = nil,
        description: String? = nil,
        timerSeconds: Int? = nil,
        permissions: GroupPermissions? = nil,
        inviteLinkApproval: Bool? = nil,
        addMembers: [String] = [],
        removeMembers: [String] = [],
        approveMembers: [String] = []
    ) {
        self.name = name
        self.description = description
        self.timerSeconds = timerSeconds
        self.permissions = permissions
        self.inviteLinkApproval = inviteLinkApproval
        self.addMembers = addMembers.map { $0.lowercased() }
        self.removeMembers = removeMembers.map { $0.lowercased() }
        self.approveMembers = approveMembers.map { $0.lowercased() }
    }
}

/// What joining through an invite link did.
public struct GroupJoinOutcome: Equatable, Sendable {
    public let groupID: String
    public let conversationID: String
    /// True while an admin must approve ("Waiting for an admin to approve").
    public let isPending: Bool

    public init(groupID: String, conversationID: String, isPending: Bool) {
        self.groupID = groupID
        self.conversationID = conversationID
        self.isPending = isPending
    }
}

/// The system rows a local group change writes (MSGR-6.3-IOS). Names come from this device's own records and stay in
/// the encrypted store; "Unknown" when none is known, never an aci.
public enum GroupPresenterText {
    public static let created = "You created the group"
    public static let renamed = "You changed the group name"
    public static let left = "You left the group"

    /// What happened to a member.
    public enum MemberEvent: Sendable {
        case added
        case approved
        case removed
    }

    /// ONE row for everyone a change added (MSGR-6.5-IOS, design/msgr/AddMembers.dc.html): first names joined the way
    /// the design joins them — "You added Mara", "You added Mara and Jonas", "You added Mara, Jonas and Dad". A missing
    /// or blank name reads "Unknown", never an aci.
    public static func added(names: [String?]) -> String {
        let firsts = names.map { name -> String in
            let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.split(separator: " ").first.map(String.init) ?? "Unknown"
        }
        return "You added \(joined(firsts))"
    }

    /// "A", "A and B", "A, B and C".
    public static func joined(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// "You added Priya", "You approved Priya", "You removed Priya".
    public static func member(_ event: MemberEvent, name: String?) -> String {
        let who = name ?? "Unknown"
        return switch event {
        case .added: "You added \(who)"
        case .approved: "You approved \(who)"
        case .removed: "You removed \(who)"
        }
    }
}
