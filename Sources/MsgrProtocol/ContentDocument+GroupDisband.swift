import Foundation

/// The `groupDisband` kind (MSGR-33.15-IOS, docs/content-schema.md "Group disband"): an admin disbanded a group.
///
/// `{"groupId":"<id>","kind":"groupDisband","timestamp":<ms>,"v":1}` — its keys are already sorted, so the default
/// canonical encoder writes the doc's vector byte for byte. Always sent 1:1; a receiver treats it only as a hint and
/// confirms with `GET /groups/{id}` before wiping anything. A missing, empty or non-UUID `groupId`, or a missing
/// timestamp, makes the document Unsupported; the id is kept lowercased.
extension ContentDocument.Wire {
    /// Writes a `groupDisband`'s fields; any other document writes nothing.
    mutating func setGroupDisband(_ document: ContentDocument) {
        guard case let .groupDisband(groupId, timestamp) = document else { return }
        kind = "groupDisband"
        self.groupId = groupId
        self.timestamp = timestamp
    }

    /// The `groupDisband` these fields hold, or nil when one is missing or the group id is not a UUID.
    var groupDisband: ContentDocument? {
        guard let groupId, let group = UUID(uuidString: groupId), let timestamp else { return nil }
        return .groupDisband(groupId: group.uuidString.lowercased(), timestamp: timestamp)
    }
}
