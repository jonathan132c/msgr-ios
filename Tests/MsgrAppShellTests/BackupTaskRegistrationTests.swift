import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-9.7-IOS AC2 / AC5: the launch registration `MsgrAppDelegate` calls (`BackupTaskRegistration.install`)
/// registers exactly `app.msgr.backup` synchronously — before launch could finish — and submits the first
/// `requiresNetworkConnectivity` / no-power request for 03:00 local; when the OS launches the task, the registered
/// handler is resolved, runs once, re-submits and completes the task with its outcome (a failure is never reported as
/// success, and no resolvable account completes it as failed — still re-submitted).
@MainActor
final class BackupTaskRegistrationTests: XCTestCase {
    final class RecordingScheduler: BackupTaskScheduling, @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: @Sendable (any BackupTaskRunning) -> Void] = [:]
        private var requests: [BackupSchedule.Request] = []

        var identifiers: [String] {
            lock.withLock { Array(handlers.keys) }
        }

        var submitted: [BackupSchedule.Request] {
            lock.withLock { requests }
        }

        func register(
            identifier: String,
            launchHandler: @escaping @Sendable (any BackupTaskRunning) -> Void
        ) -> Bool {
            lock.withLock { handlers[identifier] = launchHandler }
            return true
        }

        func submit(_ request: BackupSchedule.Request) {
            lock.withLock { requests.append(request) }
        }

        func launch(_ identifier: String, task: any BackupTaskRunning) {
            let handler = lock.withLock { handlers[identifier] }
            handler?(task)
        }
    }

    final class FakeTask: BackupTaskRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var result: Bool?
        let completed: XCTestExpectation

        init(completed: XCTestExpectation) {
            self.completed = completed
        }

        var success: Bool? {
            lock.withLock { result }
        }

        func setExpirationHandler(_: @escaping @Sendable () -> Void) {}

        func setTaskCompleted(success: Bool) {
            lock.withLock { result = success }
            completed.fulfill()
        }
    }

    private nonisolated static let now = Date(timeIntervalSince1970: 1_760_000_000) // 2025-10-09 08:53:20 UTC
    private nonisolated static let next = Date(timeIntervalSince1970: 1_760_065_200) // 2025-10-10 03:00 UTC

    @discardableResult
    private func install(
        _ scheduler: RecordingScheduler,
        makeHandler: @escaping BackupTaskRegistration.HandlerFactory
    ) -> Bool {
        BackupTaskRegistration.install(
            scheduler: scheduler, makeHandler: makeHandler, now: { Self.now }, calendar: BackupScheduleTests.utc
        )
    }

    func testLaunchRegistersAppMsgrBackupAndSubmitsTheFirstRequestBeforeReturning() {
        let scheduler = RecordingScheduler()
        XCTAssertTrue(install(scheduler) { _ in nil })
        XCTAssertEqual(scheduler.identifiers, ["app.msgr.backup"])
        XCTAssertEqual(scheduler.submitted, [BackupSchedule.Request(
            identifier: "app.msgr.backup", earliestBeginDate: Self.next,
            requiresNetworkConnectivity: true, requiresExternalPower: false
        )])
    }

    func testALaunchedTaskRunsTheRegisteredHandlerResubmitsAndCompletesWithItsOutcome() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupTaskRegistration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        let running = LiveBackupRunning(
            database: LaunchDatabase { () throws(MsgrStorageError) in database },
            keychain: keychain,
            client: MsgrClient(baseURL: root),
            transport: URLSessionAttachmentTransport(),
            localAci: "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d",
            workDirectory: root.appendingPathComponent("work")
        )
        let scheduler = RecordingScheduler()
        var resolved = 0
        install(scheduler) { submit in
            resolved += 1
            return BackupTaskHandler(
                running: running, readPath: { .wifi }, submit: submit, now: { Self.now },
                calendar: BackupScheduleTests.utc
            )
        }

        let task = FakeTask(completed: expectation(description: "the task completed"))
        scheduler.launch("app.msgr.backup", task: task)
        await fulfillment(of: [task.completed], timeout: 10)

        XCTAssertEqual(resolved, 1)
        // Backups are not set up on this store: the coordinator refuses, which is a failure, never a no-op success.
        XCTAssertEqual(task.success, false)
        XCTAssertEqual(scheduler.submitted.count, 2, "the launch submission, then the run's re-submission")
        XCTAssertEqual(scheduler.submitted.last?.earliestBeginDate, Self.next)
    }

    /// A backup task can fire while the process sits suspended in the background, and the rollback-journal database
    /// refuses every read while suspended. The run therefore holds a storage lease: storage resumes BEFORE the handler
    /// runs, and is suspended again (no other lease, not foreground) once it ended, before the task completes.
    func testALaunchedTaskResumesStorageForTheRunAndSuspendsItAfter() async {
        var events: [String] = []
        let lifecycle = BackgroundDatabaseLifecycle(
            beginTask: { _, _ in { events.append("end-task") } },
            suspend: { events.append("suspend") }, resume: { events.append("resume") }
        )
        let scheduler = RecordingScheduler()
        BackupTaskRegistration.install(
            scheduler: scheduler, makeHandler: { _ in events.append("handler"); return nil },
            lifecycle: lifecycle, now: { Self.now }, calendar: BackupScheduleTests.utc
        )
        let task = FakeTask(completed: expectation(description: "the task completed"))
        scheduler.launch("app.msgr.backup", task: task)
        await fulfillment(of: [task.completed], timeout: 10)
        XCTAssertEqual(events, ["handler"], "no handler: no run, so no lease either")

        events = []
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupTaskLease-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        guard let database = try? MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain
        ) else { return XCTFail("could not open the fixture database") }
        let running = LiveBackupRunning(
            database: LaunchDatabase { () throws(MsgrStorageError) in database },
            keychain: keychain, client: MsgrClient(baseURL: root), transport: URLSessionAttachmentTransport(),
            localAci: "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d", workDirectory: root.appendingPathComponent("work")
        )
        let leased = RecordingScheduler()
        BackupTaskRegistration.install(scheduler: leased, makeHandler: { submit in
            events.append("handler")
            return BackupTaskHandler(
                running: running, readPath: { .wifi }, submit: submit, now: { Self.now },
                calendar: BackupScheduleTests.utc
            )
        }, lifecycle: lifecycle, now: { Self.now }, calendar: BackupScheduleTests.utc)
        let run = FakeTask(completed: expectation(description: "the leased task completed"))
        leased.launch("app.msgr.backup", task: run)
        await fulfillment(of: [run.completed], timeout: 10)
        XCTAssertEqual(events, ["handler", "resume", "suspend", "end-task"])
    }

    func testATaskWithNoRegisteredAccountCompletesAsFailedAndResubmits() async {
        let scheduler = RecordingScheduler()
        install(scheduler) { _ in nil }
        let task = FakeTask(completed: expectation(description: "the task completed"))
        scheduler.launch("app.msgr.backup", task: task)
        await fulfillment(of: [task.completed], timeout: 10)
        XCTAssertEqual(task.success, false)
        XCTAssertEqual(scheduler.submitted.count, 2)
    }
}
