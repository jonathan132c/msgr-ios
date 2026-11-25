import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrStorage

/// The process's scene and push protection. Only the final background lease suspends storage; foreground entry
/// invalidates every old completion before resuming. UIKit task identifiers stay behind `BeginTask`.
@MainActor
final class BackgroundDatabaseLifecycle {
    typealias EndTask = @MainActor () -> Void
    typealias BeginTask = @MainActor (String, @escaping @MainActor () -> Void) -> EndTask?
    typealias Stop = @MainActor () async -> Void
    typealias Close = @MainActor (@escaping UploadBackoff.Sleeper) async -> Bool

    private struct Lease {
        var end: EndTask?
        let stop: Stop
        var expiring = false
    }

    private let beginTask: BeginTask
    private let sleep: UploadBackoff.Sleeper
    private let suspend: @MainActor () -> Void
    private let resume: @MainActor () -> Void
    private var leases: [UUID: Lease] = [:]
    private var sceneLease: UUID?
    private var grace: Task<Void, Never>?
    private var revision = UUID()
    private var receivedBackground = false
    private(set) var isForeground = false

    init(
        beginTask: @escaping BeginTask,
        sleep: @escaping UploadBackoff.Sleeper = UploadBackoff.taskSleep,
        suspend: @escaping @MainActor () -> Void = MsgrDatabase.suspend,
        resume: @escaping @MainActor () -> Void = MsgrDatabase.resume
    ) {
        self.beginTask = beginTask
        self.sleep = sleep
        self.suspend = suspend
        self.resume = resume
    }

    /// Must precede launch retries, service construction, observations and delivery activation.
    func active() {
        revision = UUID()
        isForeground = true
        receivedBackground = false
        grace?.cancel()
        grace = nil
        sceneLease = nil
        let old = leases.values.map(\.end)
        leases.removeAll()
        resume()
        for end in old {
            end?()
        }
    }

    /// ShellView's `activateServices()` entry: storage resumes, THEN every foreground service starts, in order. The
    /// services are injected so the ordering is test-asserted on this production path.
    func activate(services: [@MainActor () -> Void]) {
        active()
        for start in services {
            start()
        }
    }

    /// Begins protection before scheduling the single delivery timer. `close` returns only after socket.stop.
    @discardableResult
    func background(
        close: @escaping Close,
        stop: @escaping Stop
    ) -> Task<Void, Never>? {
        guard !receivedBackground else { return grace }
        revision = UUID()
        receivedBackground = true
        isForeground = false
        guard let id = begin(name: "msgr.delivery.scene", stop: stop) else { return nil }
        sceneLease = id
        let sleep = sleep
        let task = Task { [weak self] in
            guard let self, leases[id] != nil, !Task.isCancelled else { return }
            let elapsed = await close(sleep)
            guard elapsed, !Task.isCancelled, sceneLease == id else { return }
            finish(id)
            grace = nil
        }
        grace = task
        return task
    }

    /// Cold launches begin here too: protection and resume precede resolving/opening the delivery stack.
    func beginWake(name: String = "msgr.delivery.push", stop: @escaping Stop) -> UUID? {
        guard let id = begin(name: name, stop: stop) else { return nil }
        resume()
        return id
    }

    /// A wake the OS already protects (`BGProcessingTask`): a storage lease with no UIKit background task, so the run
    /// is bounded by that task's own expiry rather than a short UIKit one, and can never be denied.
    func beginProtectedWake() -> UUID {
        let id = UUID()
        leases[id] = Lease(end: nil, stop: {})
        resume()
        return id
    }

    func finish(_ id: UUID) {
        guard let lease = leases.removeValue(forKey: id) else { return }
        if !isForeground, leases.isEmpty {
            suspend()
        }
        lease.end?()
    }

    private func begin(name: String, stop: @escaping Stop) -> UUID? {
        let id = UUID()
        leases[id] = Lease(stop: stop)
        let end = beginTask(name) { [weak self] in
            guard let self, let lease = leases[id], !lease.expiring else { return }
            leases[id]?.expiring = true
            if sceneLease == id {
                grace?.cancel()
            }
            Task {
                guard self.leases[id] != nil else { return }
                await lease.stop()
                self.finish(id)
            }
        }
        guard let end else {
            finish(id)
            let deniedRevision = revision
            Task {
                guard !self.isForeground, self.revision == deniedRevision else { return }
                await stop()
            }
            return nil
        }
        leases[id]?.end = end
        return id
    }
}
