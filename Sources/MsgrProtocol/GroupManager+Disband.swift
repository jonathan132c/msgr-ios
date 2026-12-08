import Foundation
import MsgrAPI
import MsgrStorage

/// The admin's disband (MSGR-33.4-IOS, docs/content-schema.md "Group disband").
///
/// Invariants:
/// - The order is normative: `DELETE /groups/{id}` first; only after its 204 the `groupDisband` documents
///   (`MessageSender.sendGroupDisband`) to the roster as stored BEFORE the delete; then the ONE local wipe
///   (`GroupWiper.wipe` → `MessageStore.wipeGroup`, MSGR-33.15-IOS) — never a second wipe path.
/// - A 403 is `.forbidden`, a network error `.network`: nothing is sent and nothing is deleted. A 404 (the group is
///   already gone on the server) goes through `routeFailure`, which wipes the held group; nothing is sent and the
///   disband returns as done.
/// - Without a wiper (no wipe to reuse) it refuses with `.storage` before any request. Nothing here logs.
public extension GroupManager {
    /// Disbands `groupID` (admins only on the server). Returns once the group is wiped from this device.
    func disband(groupID: String) async throws(GroupFailure) {
        guard let wiper else { throw .storage }
        guard let record = try storage({ try groups.group(id: groupID) }) else { throw .notFound }
        // The wipe cascades the roster, so it is read before anything changes.
        let roster = record.members.map(\.aci)
        do throws(MsgrAPIError) {
            try await client.deleteGroup(id: record.id.lowercased())
        } catch {
            let failure = await routeFailure(error, groupID: record.id)
            // A 404 the wiper acted on: the group is already gone everywhere, so the disband is done.
            guard failure == .notFound, (try? groups.group(id: record.id)) == nil else { throw failure }
            return
        }
        // MSGR-11.232-IOS review nit, declined in part: the wipe (and so the return to the chat list) keeps waiting for
        // every copy. DELETE -> send -> ONE wipe is the normative order (docs/content-schema.md "Group disband",
        // pinned by GroupDisbandSendTests' wipe-after-the-last-send check). A time limit on the send would cut off
        // copies a slow network would still deliver. The part of the nit that is addressed: the own-device copy now
        // runs alongside the member fan-out (MessageSender+GroupDisband), so the two no longer wait for each other.
        await sender.sendGroupDisband(groupID: record.id, roster: roster)
        do throws(MsgrStorageError) {
            try await wiper.wipe(groupID: record.id)
        } catch {
            throw .storage
        }
    }
}
