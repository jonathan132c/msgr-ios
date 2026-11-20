import Foundation
@testable import MsgrAppShell
@testable import MsgrStorage
import MsgrStoriesFeature
import XCTest

@MainActor
final class StoryWiringTests: XCTestCase {
    func testFailedPhysicalExpiryStillInvalidatesPresentationAndSchedulesNextDeadline() async throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        try fixture.insert(age: 86_399_000, guid: "first")
        try fixture.insert(age: 86_398_000, guid: "second")
        let clock = TestClock(Date(timeIntervalSince1970: Double(StoryExpiryFixture.now) / 1000))
        let now: @Sendable () -> Int64 = { Int64(clock.now.timeIntervalSince1970 * 1000) }
        let model = StoriesModel(makeStore: { fixture.store }, now: now)
        defer { model.stop() }
        await model.appear()
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { model.phase == .ready && model.rows.first?.updates.count == 2 }
        }, object: nil)
        await fulfillment(of: [loaded], timeout: 3)
        try await fixture.database.queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TRIGGER abort_story_expiry BEFORE DELETE ON stories
            BEGIN SELECT RAISE(ABORT, 'injected'); END
            """)
        }
        let timers = ManualExpiryTimers()
        let invalidated = expectation(description: "failed sweep invalidates the model's expired individual update")
        let job = StoryExpiryJob(makeStore: { fixture.store }, now: now, timers: timers, onSweep: {
            model.refreshTime()
            if model.sections.new.first?.meta.hasPrefix("1 update ·") == true {
                invalidated.fulfill()
            }
        })
        defer { job.deactivate() }
        job.activate()
        await job.lastSweep?.value
        let scheduled = expectation(description: "first deadline armed")
        timers.fulfill(scheduled) { abs($0.delay - 1) < 0.001 }
        await fulfillment(of: [scheduled], timeout: 3)
        let first = try XCTUnwrap(timers.scheduled.last { !$0.isCancelled })
        let next = expectation(description: "later deadline still arms despite an undeleted expired row")
        timers.fulfill(next) { $0 !== first && abs($0.delay - 1) < 0.001 }
        clock.advance(seconds: 1)
        first.fire()
        await fulfillment(of: [invalidated, next], timeout: 3)
        await job.lastSweep?.value
        XCTAssertEqual(try fixture.store.records().count, 2, "the trigger must keep both physical rows")
        XCTAssertEqual(model.sections.new.count, 1)
        XCTAssertEqual(job.armedFor, StoryExpiryFixture.now + 2000)
    }
}
