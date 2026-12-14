import Foundation
@testable import MsgrAppShell
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.4-IOS AC3 (REG-3): the account-state channel goes live once initial sync has completed. Each test feeds the
/// gate a stream it controls and waits on the task's OWN completion (it returns once it started the publisher, or once
/// the stream ended without a completion): no sleeps, and a negative is proven by the stream ending first.
final class AccountStateChannelTests: XCTestCase {
    private func publisher(_ fixture: ShellFixture) -> AccountStatePublisher {
        AccountStatePublisher(sender: RecordingAccountSync(), store: AccountStateStore(database: fixture.database))
    }

    private func gate(
        _ publisher: AccountStatePublisher,
        linked: Bool,
        marker: @escaping @Sendable () async -> Bool = { false },
        events: [InitialStateProgress]
    ) async -> Bool {
        let (stream, continuation) = AsyncStream<InitialStateProgress>.makeStream()
        let task = AccountStateChannel.start(
            publisher,
            linked: linked,
            isInitialStateComplete: marker,
            completions: stream
        )
        for event in events {
            continuation.yield(event)
        }
        continuation.finish()
        await task.value
        let started = await publisher.isStarted
        // A started publisher observes the fixture's database: stop it before the fixture removes the directory.
        await publisher.stopAndWait()
        return started
    }

    func testThePhoneStartsAtOnce() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }

        let started = await gate(publisher(fixture), linked: false, events: [])

        XCTAssertTrue(started)
    }

    func testALinkedDeviceThatAlreadyImportedStartsAtOnce() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }

        let started = await gate(publisher(fixture), linked: true, marker: { true }, events: [])

        XCTAssertTrue(started)
    }

    func testALinkedDeviceWithoutTheMarkerDoesNotStartOnReceivingOrRejected() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }

        let started = await gate(
            publisher(fixture), linked: true, events: [.receiving(received: 1, total: 3), .rejected, .rejected]
        )

        XCTAssertFalse(started, "a linked device published before its initial sync completed")
    }

    func testALinkedDeviceStartsOnTheFirstCompletion() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }

        let started = await gate(
            publisher(fixture), linked: true, events: [.receiving(received: 1, total: 1), .rejected, .completed]
        )

        XCTAssertTrue(started)
    }

    func testACompletionBetweenSubscribingAndReadingTheMarkerStillStartsIt() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let (stream, continuation) = AsyncStream<InitialStateProgress>.makeStream()
        let publisher = publisher(fixture)

        // The importer completes while the gate is reading the marker: the marker read still says "not yet".
        let task = AccountStateChannel.start(
            publisher,
            linked: true,
            isInitialStateComplete: {
                continuation.yield(.completed)
                return false
            },
            completions: stream
        )
        await task.value

        let started = await publisher.isStarted
        await publisher.stopAndWait()
        XCTAssertTrue(started, "a completion announced during the marker read was lost")
    }

    func testCancellingTheWaitNeverStartsThePublisher() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let (stream, continuation) = AsyncStream<InitialStateProgress>.makeStream()
        let publisher = publisher(fixture)
        let task = AccountStateChannel.start(
            publisher, linked: true, isInitialStateComplete: { false }, completions: stream
        )

        task.cancel()
        await task.value
        continuation.yield(.completed)

        let started = await publisher.isStarted
        await publisher.stopAndWait()
        XCTAssertFalse(started, "a torn-down stack still started its publisher")
    }
}
