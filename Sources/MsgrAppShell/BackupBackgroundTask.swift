import Foundation
#if canImport(Network)
    import Network
#endif
#if os(iOS) && canImport(BackgroundTasks)
    import BackgroundTasks
#endif

/// One launched `app.msgr.backup` task, as the OS hands it over (`BGProcessingTask` on device, a fake in tests).
protocol BackupTaskRunning: AnyObject, Sendable {
    /// Runs when the OS ends the task's time early.
    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void)
    func setTaskCompleted(success: Bool)
}

/// Registers and submits the backup task (`BGTaskScheduler` on device, a recording fake in tests).
protocol BackupTaskScheduling: Sendable {
    /// Registers `launchHandler` for `identifier`; false when the OS refused (an identifier missing from
    /// BGTaskSchedulerPermittedIdentifiers, or a registration after launch finished).
    func register(identifier: String, launchHandler: @escaping @Sendable (any BackupTaskRunning) -> Void) -> Bool
    func submit(_ request: BackupSchedule.Request)
}

/// The launch-time registration of `app.msgr.backup` (MSGR-9.7-IOS), plain Swift so `swift test` pins it:
/// `MsgrAppDelegate.application(_:didFinishLaunchingWithOptions:)` calls `install` BEFORE it returns (the OS requires
/// every launch handler to be registered before launch finishes), which registers the handler and submits the first
/// request for 03:00 local. When the task fires, the handler is resolved from the stored credential (no screen
/// exists), runs once, re-submits, and only then completes the task — an expiry cancels the run (which then reports
/// failure and still re-submits). Never in a DEBUG UI-test launch (no network).
@MainActor
enum BackupTaskRegistration {
    typealias HandlerFactory = @MainActor (_ submit: @escaping @Sendable (BackupSchedule.Request) -> Void)
        -> BackupTaskHandler?

    /// The run in flight, for the storage lease's expiry.
    private final class Run {
        var task: Task<BackupTaskOutcome, Never>?
    }

    /// `lifecycle` holds a storage lease for the run: it resumes storage first (a task can fire while the process
    /// sits suspended in the background, and the rollback-journal database refuses every read while suspended) and
    /// suspends it again once the run ended, unless something else still protects storage.
    @discardableResult
    static func install(
        scheduler: any BackupTaskScheduling,
        makeHandler: @escaping HandlerFactory,
        lifecycle: BackgroundDatabaseLifecycle? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) -> Bool {
        let submit: @Sendable (BackupSchedule.Request) -> Void = { scheduler.submit($0) }
        let registered = scheduler.register(identifier: BackupSchedule.taskIdentifier) { task in
            Task { @MainActor in
                guard let handler = makeHandler(submit) else {
                    submit(BackupSchedule.request(after: now(), calendar: calendar))
                    task.setTaskCompleted(success: false)
                    return
                }
                let box = Run()
                let lease = lifecycle?.beginWake(name: "msgr.backup") { box.task?.cancel() }
                let run = Task { await handler.handle() }
                box.task = run
                // MSGR-11.169-IOS: the cancel reaches the runner's archive build too (the writer checks it at
                // every page boundary), so `setTaskCompleted` follows the expiry promptly, not after the build.
                task.setExpirationHandler { run.cancel() }
                let outcome = await run.value
                if let lease {
                    lifecycle?.finish(lease)
                }
                task.setTaskCompleted(success: outcome.completedSuccessfully)
            }
        }
        if registered {
            submit(BackupSchedule.request(after: now(), calendar: calendar))
        }
        return registered
    }

    /// The production registration from the app delegate's launch.
    static func installAtLaunch() {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return
            }
        #endif
        #if os(iOS) && canImport(BackgroundTasks)
            install(scheduler: SystemBackupTaskScheduler(), makeHandler: { submit in
                AppEnvironment.launch.makeBackupTaskHandler(submit: submit)
            }, lifecycle: DeliveryHub.lifecycle)
        #endif
    }
}

#if os(iOS) && canImport(BackgroundTasks)
    /// `BGTaskScheduler.shared`: a `BGProcessingTaskRequest` per `BackupSchedule.Request`. A refused submission (the
    /// simulator, Background App Refresh off) is dropped: the next launch submits again.
    struct SystemBackupTaskScheduler: BackupTaskScheduling {
        func register(
            identifier: String,
            launchHandler: @escaping @Sendable (any BackupTaskRunning) -> Void
        ) -> Bool {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                launchHandler(SystemBackupTask(task: task))
            }
        }

        func submit(_ request: BackupSchedule.Request) {
            let processing = BGProcessingTaskRequest(identifier: request.identifier)
            processing.requiresNetworkConnectivity = request.requiresNetworkConnectivity
            processing.requiresExternalPower = request.requiresExternalPower
            processing.earliestBeginDate = request.earliestBeginDate
            try? BGTaskScheduler.shared.submit(processing)
        }
    }

    /// The OS task, behind `BackupTaskRunning`.
    private final class SystemBackupTask: BackupTaskRunning, @unchecked Sendable {
        private let task: BGTask

        init(task: BGTask) {
            self.task = task
        }

        func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
            task.expirationHandler = handler
        }

        func setTaskCompleted(success: Bool) {
            task.setTaskCompleted(success: success)
        }
    }
#endif

/// The current network path from `NWPathMonitor`: the first update the monitor delivers, then it is cancelled.
/// Without the Network framework the path reads offline, so nothing is uploaded.
enum BackupPathReader {
    static func current() async -> BackupPathStatus {
        #if canImport(Network)
            let monitor = NWPathMonitor()
            let once = OncePath()
            return await withCheckedContinuation { continuation in
                monitor.pathUpdateHandler = { path in
                    guard once.claim() else { return }
                    monitor.cancel()
                    continuation.resume(returning: status(of: path))
                }
                monitor.start(queue: DispatchQueue(label: "app.msgr.backup.path"))
            }
        #else
            return .offline
        #endif
    }

    #if canImport(Network)
        static func status(of path: NWPath) -> BackupPathStatus {
            BackupPathStatus(
                isSatisfied: path.status == .satisfied,
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            )
        }

        /// Resumes the continuation exactly once.
        private final class OncePath: @unchecked Sendable {
            private let lock = NSLock()
            private var claimed = false

            func claim() -> Bool {
                lock.withLock {
                    guard !claimed else { return false }
                    claimed = true
                    return true
                }
            }
        }
    #endif
}
