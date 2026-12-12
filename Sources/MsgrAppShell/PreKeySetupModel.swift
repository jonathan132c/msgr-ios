import MsgrProtocol
import Observation

/// Drives the device's prekey lifecycle from the shell (MSGR-4.4-IOS): the initial upload right after registration
/// (and on a launch that finds it unfinished), then `rotateIfNeeded` on every foreground. MSGR-4.7-IOS calls
/// `rotateIfNeeded` on every WebSocket connect too.
///
/// Invariants: one run at a time (a trigger while one is in flight is dropped — the running one covers it); a retryable
/// failure never ends a run (`PreKeyManager` backs off and retries), any other non-fatal failure leaves the state as it
/// is for the next trigger; `.identityMismatch` and `.notRegistered` are the terminal `.reregisterRequired` (on a
/// linked device, MSGR-32.8-IOS, `.notRegistered` — a 401 — is left to `DeviceUnlink` instead).
@Observable
@MainActor
final class PreKeySetupModel {
    enum State: Equatable {
        /// Not known yet, or nothing outstanding to show.
        case idle
        /// The initial upload has not been acknowledged: the shell shows the non-blocking "Finishing setup…" banner.
        case finishing
        /// The server holds this device's prekeys.
        case ready
        /// The server refused this device's identity or credential; only registering again recovers.
        case reregisterRequired
    }

    private(set) var state: State = .idle

    @ObservationIgnored private let makeManager: @Sendable () throws -> PreKeyManager
    @ObservationIgnored private let reregistersOnRejection: Bool
    @ObservationIgnored private var manager: PreKeyManager?
    @ObservationIgnored private var running: Task<Void, Never>?

    /// `makeManager` opens the database and builds the manager; it runs on the first trigger and again on a later one
    /// if it threw. Construction runs off the main actor. MSGR-32.8-IOS: `reregistersOnRejection` false (a linked
    /// device) keeps a refused credential (`.notRegistered`, a 401) out of `.reregisterRequired`: registration is
    /// never built on a linked device, and the manager's client already told `DeviceUnlink`, which verifies the
    /// rejection and erases the device when the server really unlinked it. A phone keeps the Re-register screen.
    init(reregistersOnRejection: Bool = true, makeManager: @escaping @Sendable () throws -> PreKeyManager) {
        self.reregistersOnRejection = reregistersOnRejection
        self.makeManager = makeManager
    }

    /// The initial upload (a no-op once done). Called when registration completes, before the tabs show, and when the
    /// tabs appear on a later launch.
    func start() {
        run { manager async throws(PreKeyFailure) in try await manager.generateInitialBatch() }
    }

    /// Rotation, refill and prune; finishes an interrupted initial upload first.
    func rotateIfNeeded() {
        run { manager async throws(PreKeyFailure) in try await manager.rotateIfNeeded() }
    }

    private func run(_ operation: @escaping @Sendable (PreKeyManager) async throws(PreKeyFailure) -> Void) {
        guard running == nil, state != .reregisterRequired else { return }
        running = Task { [weak self] in
            await self?.perform(operation)
            self?.running = nil
        }
    }

    /// Awaits completion of the current lifecycle run.
    func waitForCurrentRun() async {
        await running?.value
    }

    private func perform(_ operation: @Sendable (PreKeyManager) async throws(PreKeyFailure) -> Void) async {
        guard let manager = await resolveManager() else {
            return
        }
        do throws(PreKeyFailure) {
            if try await manager.initialUploadPending() {
                state = .finishing
            }
            try await operation(manager)
            state = .ready
        } catch .identityMismatch {
            state = .reregisterRequired
        } catch .notRegistered {
            if reregistersOnRejection {
                state = .reregisterRequired
            }
        } catch {
            // Cancelled, a storage failure or a refusal no retry fixes: keep the state; the next foreground retries.
        }
    }

    private func resolveManager() async -> PreKeyManager? {
        if let manager {
            return manager
        }
        let factory = makeManager
        do {
            let resolved = try await Task.detached { try factory() }.value
            manager = resolved
            return resolved
        } catch {
            // Retry on the next trigger without claiming an upload is pending.
            return nil
        }
    }
}
