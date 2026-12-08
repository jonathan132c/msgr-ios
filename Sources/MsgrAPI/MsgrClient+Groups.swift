import Foundation

/// The group routes (MSGR-6.3-IOS over MSGR-6.1-SERVER), all device-auth. Like every route here they never log: the
/// group id and the invite link id are path segments (who talks to whom, and a join capability), and the state is
/// ciphertext the server cannot read anyway.
///
/// 409 / 410 answers keep their group-specific bodies as `.http(status, body)`; `GroupMismatchedDevices`,
/// `GroupStaleDevices` and `GroupRevisionConflict` read them back.
public extension MsgrClient {
    /// `POST /groups`.
    func createGroup(_ request: CreateGroupRequest) async throws(MsgrAPIError) -> CreateGroupResponse {
        try await send(.post, ["groups"], auth: .device, body: request)
    }

    /// `GET /groups/{id}`: the current roster, permissions, revision and sealed state (active members only).
    func fetchGroup(id: String) async throws(MsgrAPIError) -> GroupResponse {
        try await send(.get, ["groups", id], auth: .device)
    }

    /// `PATCH /groups/{id}`. A stale `revision` throws `.http(409, …)`, read with `GroupRevisionConflict`.
    func patchGroup(id: String, _ request: GroupPatchRequest) async throws(MsgrAPIError) -> GroupRevisionResponse {
        try await send(.patch, ["groups", id], auth: .device, body: request)
    }

    /// `DELETE /groups/{id}` (MSGR-33.4-IOS): disbands the group — 204 for an admin, 403 for a member or pending
    /// caller, 404 for an unknown id (every later group route answers 404 for it).
    func deleteGroup(id: String) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["groups", id], auth: .device)
    }

    /// `PUT /groups/{id}/messages`: one sender-key ciphertext fanned out to every member device.
    func submitGroupMessages(groupID: String, batch: GroupMessageBatch) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.put, ["groups", groupID, "messages"], auth: .device, body: batch)
    }

    /// `POST /groups/{id}/invite-link`: mints (or replaces) the invite link; admins only.
    func mintInviteLink(groupID: String) async throws(MsgrAPIError) -> InviteLinkResponse {
        try await send(.post, ["groups", groupID, "invite-link"], auth: .device, body: EmptyBody())
    }

    /// `POST /groups/join/{linkId}`: joins through an invite link; `role` is `pending` while an admin must approve.
    func joinGroup(linkId: String) async throws(MsgrAPIError) -> JoinGroupResponse {
        try await send(.post, ["groups", "join", linkId], auth: .device, body: EmptyBody())
    }
}
