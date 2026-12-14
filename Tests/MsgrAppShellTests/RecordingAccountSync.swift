import Foundation
@testable import MsgrProtocol
import XCTest

@MainActor
extension XCTestCase {
    /// Waits (bounded, named) until `condition` holds on state that is NOT `@Observable` (a recorder, a collected
    /// stream), by polling it: the effect's own signal, never a fixed sleep.
    func awaitPolled(
        _ description: String,
        timeout: TimeInterval = 30,
        _ condition: @escaping @Sendable () -> Bool
    ) async {
        let signal = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        signal.expectationDescription = description
        await fulfillment(of: [signal], timeout: timeout)
    }
}

/// MSGR-32.4-IOS: an `AccountStateSyncing` that sends nothing and records the KIND of every document it was asked to
/// send, so a test can wait on (or rule out) a send without a relay. `outcome` is what every send reports.
final class RecordingAccountSync: AccountStateSyncing, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private let outcome: MessageSender.SyncOutcome

    init(outcome: MessageSender.SyncOutcome = .sent) {
        self.outcome = outcome
    }

    /// Every kind sent so far, in order.
    var kinds: [String] {
        lock.withLock { recorded }
    }

    func syncAccountState(_ state: ContentDocument.AccountState) async -> MessageSender.SyncOutcome {
        lock.withLock { recorded.append(state.kind) }
        return outcome
    }

    func ownAci() async -> String? {
        "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    }

    func accountStateTimestamp() async -> Int64 {
        1_800_000_000_000
    }
}
