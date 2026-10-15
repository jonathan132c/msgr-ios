import Foundation
import GRDB
import LibSignalClient

/// A synchronous protocol operation owns one queue transaction. LibSignal's callbacks reuse its connection through
/// StoreContext instead of re-entering GRDB. The capability expires when the operation returns and cannot be used
/// with another database or from another thread.
private final class ProtocolTransactionContext: StoreContext {
    let owner: MsgrDatabase
    let thread = Thread.current
    var connection: Database?

    init(owner: MsgrDatabase, connection: Database) {
        self.owner = owner
        self.connection = connection
    }
}

extension MsgrDatabase {
    func protocolTransaction<T>(_ operation: (StoreContext) throws -> T) throws -> T {
        try queue.write { db in
            let context = ProtocolTransactionContext(owner: self, connection: db)
            defer { context.connection = nil }
            return try operation(context)
        }
    }

    /// A normal callback opens its own transaction; a scoped callback stays on its already-owned connection.
    func withProtocolDatabase<T>(context: StoreContext, _ operation: (Database) throws -> T) throws -> T {
        guard let scoped = context as? ProtocolTransactionContext else {
            guard context is NullContext else { throw MsgrStorageError.writeFailed }
            return try queue.write(operation)
        }
        guard scoped.owner === self, scoped.thread === Thread.current, let db = scoped.connection else {
            throw MsgrStorageError.writeFailed
        }
        return try operation(db)
    }
}

public extension MsgrSignalProtocolStore {
    /// Commits all synchronous LibSignal callbacks together, or rolls every one back. Pass the supplied context to
    /// every callback and to MessageStore's envelope operations. Network work and delivery ACKs belong after return.
    func withTransaction<T>(_ operation: (StoreContext) throws -> T) throws -> T {
        try database.protocolTransaction(operation)
    }
}
