import Foundation
import GRDB

/// Sender keys for groups (MSGR-6.3-IOS).
public extension MsgrSignalProtocolStore {
    /// Deletes every stored sender key (this device's own chain and every member's) for `distributionId`, the group id.
    /// A member removal calls it (through `GroupStore.rotateKey`, or directly) so the next send creates and
    /// redistributes a fresh chain the removed member never received. A no-op when none is stored.
    func clearSenderKeys(distributionId: UUID) throws {
        let distribution = distributionId.uuidString
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM sender_keys WHERE distribution_id = ?", arguments: [distribution])
        }
    }

    /// How many sender-key records are stored for `distributionId` (any sender, any device).
    func senderKeyCount(distributionId: UUID) throws -> Int {
        let distribution = distributionId.uuidString
        return try database.queue.write { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM sender_keys WHERE distribution_id = ?",
                arguments: [distribution]
            ) ?? 0
        }
    }
}
