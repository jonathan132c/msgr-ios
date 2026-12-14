import Foundation
import MsgrProtocol

/// When the account-state publisher starts (MSGR-32.4-IOS, docs/linked-account-state.md "Consumer and producer").
///
/// The phone starts it at once. A linked device starts it only once its initial sync has completed, so a folder list
/// or privacy toggle the iPad has not received yet is never published over the phone's real state: the completion
/// marker `LinkedStateImporter` writes in the same transaction as the import, or the first `.completed` the importer
/// announces afterwards, whichever is seen first.
///
/// Invariants:
/// - The caller subscribes (`completions`) BEFORE `start` reads the marker, and the importer writes the marker before
/// it
///   publishes `.completed`, so a completion between the two is never missed.
/// - `.receiving` and `.rejected` never start it (a rejected response leaves no marker).
/// - The returned task is the only thing that can start the publisher; cancelling it on teardown ends the wait.
/// - Inbound account-state apply is NOT gated here: the processor applies own-aci sync envelopes from delivery start
///   under last-writer-wins, and the initial-state import merges through the same version store.
enum AccountStateChannel {
    static func start(
        _ publisher: AccountStatePublisher,
        linked: Bool,
        isInitialStateComplete: @escaping @Sendable () async -> Bool,
        completions: AsyncStream<InitialStateProgress>
    ) -> Task<Void, Never> {
        Task {
            guard linked else {
                await publisher.start()
                return
            }
            if await isInitialStateComplete() {
                if !Task.isCancelled {
                    await publisher.start()
                }
                return
            }
            for await progress in completions {
                if Task.isCancelled {
                    return
                }
                if progress == .completed {
                    await publisher.start()
                    return
                }
            }
        }
    }
}
