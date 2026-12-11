/// Every string of the linked device's initial-sync overlay (MSGR-32.13-IOS). The title is the ticket's; the artboard
/// set has no overlay, so the other copy stays minimal.
enum InitialSyncPresenter {
    static let title = "Syncing with your phone"
    static let waiting = "Waiting for your phone. Keep it nearby and online."
    static let announcement = "Syncing with your phone"
    /// Shown once the re-request cycle gave up (`InitialSyncModel.isStalled`), above Try again.
    static let stalled = "Your phone hasn't answered. Make sure it is nearby and online, then try again."
    static let retry = "Try again"

    /// The line under the title for `state`.
    static func progress(_ state: InitialSyncModel.State) -> String {
        switch state {
        case .checking, .complete: ""
        case let .syncing(received, total):
            total > 0 ? "Received \(received) of \(total) parts" : waiting
        }
    }
}
