import Foundation

/// Read-only state MSGR-8.5-IOS's CallKit bridge reconciles a content-free VoIP push's placeholder against once the
/// push's pull has finished. The events stream says the same thing, but asynchronously: when the pull returns, the
/// `.incoming` / `.missed` it caused may still be buffered, so the bridge asks the coordinator directly instead of
/// guessing from what it has consumed so far. Nothing here changes state; the coordinator stays the one state machine.
public extension CallCoordinator {
    /// Every call id this coordinator has reported `.missed` (stale on arrival, or hung up while it rang), so a caller
    /// can tell whether a pull produced a new missed call.
    func missedCallIds() -> Set<String> {
        reportedMissed
    }
}
