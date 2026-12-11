/// Every string of the linked device's initial-sync overlay (MSGR-32.13-IOS). The title is the ticket's; the artboard
/// set has no overlay, so the other copy stays minimal.
enum InitialSyncPresenter {
    static let title = "Syncing with your phone"
    static let waiting = "Waiting for your phone. Keep it nearby and online."
    static let announcement = "Syncing with your phone"

    /// The line under the title for `state`.
    static func progress(_ state: InitialSyncModel.State) -> String {
        switch state {
        case .checking, .complete: ""
        case let .syncing(received, total):
            total > 0 ? "Received \(received) of \(total) parts" : waiting
        }
    }
}
