import Foundation

// MSGR-6.3-IOS: the group routes MSGR-6.1-SERVER implements (msgr-server src/groups/routes.ts). Field names are the
// wire names verbatim; `stateCiphertext` and envelope `content` are base64 `Data`. The relay never sees a group name,
// description or avatar: those travel only inside `stateCiphertext`, sealed under the group key on the device.

/// One roster row on the wire: a lowercase aci and `admin` / `member` (`pending` only in responses and PATCH echoes).
public struct GroupMemberWire: Codable, Equatable, Sendable {
    public let aci: String
    public let role: String

    public init(aci: String, role: String) {
        self.aci = aci
        self.role = role
    }
}

/// The four permissions, each `admins` or `members`.
public struct GroupPermissionsWire: Codable, Equatable, Sendable {
    public let addMembers: String
    public let sendMessages: String
    public let editInfo: String
    public let pinMessages: String

    public init(addMembers: String, sendMessages: String, editInfo: String, pinMessages: String) {
        self.addMembers = addMembers
        self.sendMessages = sendMessages
        self.editInfo = editInfo
        self.pinMessages = pinMessages
    }
}

/// `POST /groups` request. The caller is always made an admin by the server, so `members` lists the others.
public struct CreateGroupRequest: Codable, Equatable, Sendable {
    public let members: [GroupMemberWire]
    public let stateCiphertext: Data
    public let permissions: GroupPermissionsWire
    public let inviteLinkApproval: Bool?
    /// MSGR-33.2-SERVER / MSGR-33.10-IOS: the admin's screenshot requirement; nil is omitted (relay default false).
    public let blockScreenshotters: Bool?

    public init(
        members: [GroupMemberWire],
        stateCiphertext: Data,
        permissions: GroupPermissionsWire,
        inviteLinkApproval: Bool? = nil,
        blockScreenshotters: Bool? = nil
    ) {
        self.members = members
        self.stateCiphertext = stateCiphertext
        self.permissions = permissions
        self.inviteLinkApproval = inviteLinkApproval
        self.blockScreenshotters = blockScreenshotters
    }
}

/// `POST /groups` response: the new group's id (a lowercase UUID) and its first revision.
public struct CreateGroupResponse: Codable, Equatable, Sendable {
    public let id: String
    public let revision: Int

    public init(id: String, revision: Int) {
        self.id = id
        self.revision = revision
    }
}

/// `GET /groups/{id}` response, for an active member.
public struct GroupResponse: Codable, Equatable, Sendable {
    public let id: String
    public let revision: Int
    public let members: [GroupMemberWire]
    public let permissions: GroupPermissionsWire
    public let stateCiphertext: Data
    public let inviteLinkApproval: Bool
    /// MSGR-33.10-IOS: the group's screenshot requirement as the relay holds it. Nil when the relay does not return the
    /// field yet (a relay without MSGR-33.2-SERVER): the stored value is then left unchanged, never read as false.
    public let blockScreenshotters: Bool?

    public init(
        id: String,
        revision: Int,
        members: [GroupMemberWire],
        permissions: GroupPermissionsWire,
        stateCiphertext: Data,
        inviteLinkApproval: Bool,
        blockScreenshotters: Bool? = nil
    ) {
        self.blockScreenshotters = blockScreenshotters
        self.id = id
        self.revision = revision
        self.members = members
        self.permissions = permissions
        self.stateCiphertext = stateCiphertext
        self.inviteLinkApproval = inviteLinkApproval
    }
}

/// `PATCH /groups/{id}` request: the revision the change was made against plus at least one change. `members` is the
/// full replacement roster.
public struct GroupPatchRequest: Codable, Equatable, Sendable {
    public let revision: Int
    public let members: [GroupMemberWire]?
    public let permissions: GroupPermissionsWire?
    public let stateCiphertext: Data?
    public let inviteLinkApproval: Bool?
    /// MSGR-33.10-IOS: an admin's change of the group's screenshot requirement; nil is omitted, so every existing
    /// PATCH body keeps its bytes.
    public let blockScreenshotters: Bool?

    public init(
        revision: Int,
        members: [GroupMemberWire]? = nil,
        permissions: GroupPermissionsWire? = nil,
        stateCiphertext: Data? = nil,
        inviteLinkApproval: Bool? = nil,
        blockScreenshotters: Bool? = nil
    ) {
        self.blockScreenshotters = blockScreenshotters
        self.revision = revision
        self.members = members
        self.permissions = permissions
        self.stateCiphertext = stateCiphertext
        self.inviteLinkApproval = inviteLinkApproval
    }
}

/// `PATCH /groups/{id}` response: the new revision.
public struct GroupRevisionResponse: Codable, Equatable, Sendable {
    public let revision: Int

    public init(revision: Int) {
        self.revision = revision
    }
}

/// `PUT /groups/{id}/messages` request: ONE sender-key ciphertext addressed to every member device (the same bytes in
/// every entry), all sharing one timestamp.
public struct GroupMessageBatch: Codable, Equatable, Sendable {
    /// One device's entry.
    public struct Message: Codable, Equatable, Sendable {
        public let destinationAci: String
        public let destinationDeviceId: Int
        public let destinationRegistrationId: Int
        public let type: String
        public let content: Data

        public init(
            destinationAci: String,
            destinationDeviceId: Int,
            destinationRegistrationId: Int,
            type: String,
            content: Data
        ) {
            self.destinationAci = destinationAci
            self.destinationDeviceId = destinationDeviceId
            self.destinationRegistrationId = destinationRegistrationId
            self.type = type
            self.content = content
        }
    }

    public let timestamp: Int64
    public let messages: [Message]

    public init(timestamp: Int64, messages: [Message]) {
        self.timestamp = timestamp
        self.messages = messages
    }
}

/// One device in a group 409 / 410 body.
public struct GroupDeviceAddress: Codable, Equatable, Hashable, Sendable {
    public let aci: String
    public let deviceId: Int

    public init(aci: String, deviceId: Int) {
        self.aci = aci
        self.deviceId = deviceId
    }
}

/// 409 body on `PUT /groups/{id}/messages`: devices the batch missed and devices it named that are gone. Arrives as
/// `MsgrAPIError.http(409, body)` (the 1:1 `MismatchedDevices` shape lists bare ids); `init?(_:)` reads it back.
public struct GroupMismatchedDevices: Codable, Equatable, Sendable {
    public let missingDevices: [GroupDeviceAddress]
    public let extraDevices: [GroupDeviceAddress]

    public init(missingDevices: [GroupDeviceAddress], extraDevices: [GroupDeviceAddress]) {
        self.missingDevices = missingDevices
        self.extraDevices = extraDevices
    }

    /// The body of a 409 `error`, or nil for any other error or body.
    public init?(_ error: MsgrAPIError) {
        guard case let .http(409, body) = error,
              let decoded = try? MsgrWire.makeDecoder().decode(Self.self, from: body)
        else { return nil }
        self = decoded
    }
}

/// 410 body on `PUT /groups/{id}/messages`: devices whose registration id changed.
public struct GroupStaleDevices: Codable, Equatable, Sendable {
    public let staleDevices: [GroupDeviceAddress]

    public init(staleDevices: [GroupDeviceAddress]) {
        self.staleDevices = staleDevices
    }

    /// The body of a 410 `error`, or nil for any other error or body.
    public init?(_ error: MsgrAPIError) {
        guard case let .http(410, body) = error,
              let decoded = try? MsgrWire.makeDecoder().decode(Self.self, from: body)
        else { return nil }
        self = decoded
    }
}

/// 409 `REVISION_MISMATCH` body on `PATCH /groups/{id}`: the group's current revision.
public struct GroupRevisionConflict: Decodable, Equatable, Sendable {
    public let revision: Int

    public init(revision: Int) {
        self.revision = revision
    }

    /// The current revision a 409 `error` names, or nil for any other error or body.
    public init?(_ error: MsgrAPIError) {
        guard case let .http(409, body) = error,
              let decoded = try? MsgrWire.makeDecoder().decode(Self.self, from: body)
        else { return nil }
        self = decoded
    }
}

/// `POST /groups/{id}/invite-link` response: the new link id, 32 hex characters. Minting replaces any earlier link.
public struct InviteLinkResponse: Codable, Equatable, Sendable {
    public let linkId: String

    public init(linkId: String) {
        self.linkId = linkId
    }
}

/// `POST /groups/join/{linkId}` response: the group, the caller's role (`pending` while an admin must approve) and the
/// group's revision.
public struct JoinGroupResponse: Codable, Equatable, Sendable {
    public let id: String
    public let role: String
    public let revision: Int

    public init(id: String, role: String, revision: Int) {
        self.id = id
        self.role = role
        self.revision = revision
    }
}
