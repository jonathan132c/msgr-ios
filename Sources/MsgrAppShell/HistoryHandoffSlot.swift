import Foundation
import MsgrProtocol

/// What the link flow hands the history import (MSGR-32.14-IOS): the provisioning socket, still open, and the link
/// session's one-shot key that can open the phone's later decision, with the binding that decision must carry.
///
/// Memory only, never Codable, never described: the key and the socket exist only in this process.
struct HistoryHandoff: @unchecked Sendable, CustomStringConvertible, CustomReflectable {
    let channel: any ProvisioningChannel
    let key: HistoryDecisionKey
    /// The account, device id and link code the decision must name (`HistoryTransferEnvelope.open` refuses others).
    let binding: HistoryTransferEnvelope.Binding
    /// When this iPad's own link session started (ms-epoch): the importer's media-window floor.
    let linkStartedAt: Int64

    var description: String {
        "HistoryHandoff(<redacted>)"
    }

    var customMirror: Mirror {
        Mirror(self, children: [], displayStyle: .struct)
    }
}

/// The process-wide, memory-only, take-once place the link screen leaves its `HistoryHandoff` for the shell
/// (`AppEnvironment.historyHandoffs`, the same static-feed pattern as `initialStateProgressFeed`). A hand-off nobody
/// takes is cancelled and discarded when a newer one replaces it; a relaunch loses it, which is the contract's
/// "a killed app abandons the session".
final class HistoryHandoffSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: HistoryHandoff?

    /// Stores `handoff`; one still waiting is cancelled and discarded first.
    func put(_ handoff: HistoryHandoff) {
        let replaced = lock.withLock { () -> HistoryHandoff? in
            defer { pending = handoff }
            return pending
        }
        replaced?.channel.cancel()
        replaced?.key.discard()
    }

    /// The waiting hand-off, handed over exactly once.
    func take() -> HistoryHandoff? {
        lock.withLock { () -> HistoryHandoff? in
            defer { pending = nil }
            return pending
        }
    }

    /// Whether a hand-off waits (tests).
    var isEmpty: Bool {
        lock.withLock { pending == nil }
    }
}

extension AppEnvironment {
    /// The one slot between `DeviceLinkModel` and the shell's history import.
    static let historyHandoffs = HistoryHandoffSlot()
}
