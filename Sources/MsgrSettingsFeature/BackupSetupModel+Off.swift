import Foundation
import Observation

/// Turn off on the configured Secure backups screen (MSGR-9.7-IOS), macOS-buildable so every behaviour is pinned by
/// `swift test`.
///
/// Invariants:
/// - Nothing is deleted until the confirmation naming the consequence was accepted (`confirmTurnOff`); Cancel and a
///   dismissal call nothing.
/// - `onTurnedOff` (the setup model's hook to the Privacy row) is called only after `BackupLifecycleManaging.turnOff`
///   succeeded — the server deleted the stored backup and this phone cleared its keys. A failure shows its static
///   message and never claims the backup was deleted (`.notDeleted`) or that backups are off (`.cleanupIncomplete`).
/// - One Turn off at a time. Nothing here logs.
@MainActor
@Observable
public final class BackupOffModel {
    /// Whether the confirmation is up.
    public var isConfirming = false
    /// Whether Turn off is in flight.
    public private(set) var isWorking = false
    /// The last failed Turn off; cleared when a new one is requested.
    public private(set) var failure: BackupOffError?

    /// Called after a successful Turn off (set by `BackupSetupModel`).
    @ObservationIgnored var onTurnedOff: @MainActor () -> Void = {}
    @ObservationIgnored private let lifecycle: any BackupLifecycleManaging

    public init(lifecycle: any BackupLifecycleManaging) {
        self.lifecycle = lifecycle
    }

    /// The Turn off row: raises the confirmation, nothing else.
    public func requestTurnOff() {
        guard !isWorking else { return }
        failure = nil
        isConfirming = true
    }

    /// The confirmation's Cancel (or a dismissal): nothing is sent.
    public func cancelTurnOff() {
        isConfirming = false
    }

    /// The confirmation's Turn off and delete.
    @discardableResult
    public func confirmTurnOff() async -> Bool {
        isConfirming = false
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try await lifecycle.turnOff()
        } catch {
            failure = error
            return false
        }
        failure = nil
        onTurnedOff()
        return true
    }
}
