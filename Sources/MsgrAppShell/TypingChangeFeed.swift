import Foundation
import MsgrProtocol

/// One subscriber's view of `TypingState.changes()` (MSGR-22.4-IOS), pulled on the CONSUMER's task: the typing seams
/// build their streams with `AsyncStream(unfolding:)` over it, so an update — and the database reads it makes (the
/// Typing indicators preference, the roster's names) — is computed only while someone awaits the next one. A seam once
/// fed a detached task instead, which could still be reading the store after its consumer had gone (a test's fixture
/// removed, the process exiting); here nothing runs once the consumer stops asking, and dropping the stream drops the
/// subscription.
actor TypingChangeFeed {
    private let state: TypingState
    private var subscription: AsyncStream<Void>?

    init(state: TypingState) {
        self.state = state
    }

    /// Waits for the next change (the first call returns at once), or false once the state stops announcing.
    nonisolated func next() async -> Bool {
        var iterator = await changes().makeAsyncIterator()
        return await iterator.next() != nil
    }

    /// The one subscription, made on first use.
    private func changes() async -> AsyncStream<Void> {
        if let subscription {
            return subscription
        }
        let made = await state.changes()
        subscription = made
        return made
    }
}
