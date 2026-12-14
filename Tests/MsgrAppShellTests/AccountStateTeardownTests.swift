import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
import MsgrRegistration
@testable import MsgrStorage
import XCTest

/// MSGR-11.265-IOS (the MSGR-32.4-IOS review nit on `AccountStateChannel`): teardown waits for the account-state start
/// task, so a start already past its cancellation check finishes BEFORE `stop()` and the retired database is never
/// observed after sign-out. Each test waits on the start task's own completion (`await start.value`) or on a named
/// signal (the cancellation handler, the gate): no sleeps. The two ordering tests loop because, without the wait, the
/// start and the stop are two unordered hops onto the publisher actor.
@MainActor
final class AccountStateTeardownTests: XCTestCase {
    private static let iterations = 50
    /// Bound for the one wait that could hang if the teardown's new await were unbounded.
    private static let hangBound: TimeInterval = 10

    /// A gate that, unlike a task's `for await`, does not end when the waiting task is cancelled.
    private actor Gate {
        private var isOpen = false
        private var waiter: CheckedContinuation<Void, Never>?

        func wait() async {
            if isOpen {
                return
            }
            await withCheckedContinuation { waiter = $0 }
        }

        func release() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    private func publisher(_ fixture: ShellFixture) -> AccountStatePublisher {
        AccountStatePublisher(sender: RecordingAccountSync(), store: AccountStateStore(database: fixture.database))
    }

    /// The production parts' coordinator and store (the fields `stopAccountState` does not touch), carrying the
    /// publisher and start task under test; the stack's own linked start is retired first.
    private func makeParts(
        _ fixture: ShellFixture,
        accountState: AccountStatePublisher,
        start: Task<Void, Never>
    ) async throws -> DeliveryModel.Parts {
        let environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        let hooks = DeliveryModel.Hooks(afterDrain: {}, onNewText: { _ in }, onReplaced: {}, onAttachmentAcked: {})
        // A linked credential whose initial sync never completes: the stack's own start only waits, and is cancelled.
        let credential = DeviceCredential(aci: fixture.credential.aci, deviceId: 2, password: "pw")
        let built = try environment.makeDeliveryParts(
            hooks: hooks, client: fixture.server.client, credential: credential
        )
        await built.stopAccountState()
        return DeliveryModel.Parts(
            coordinator: built.coordinator,
            messages: built.messages,
            accountState: accountState,
            accountStateStart: start
        )
    }

    func testTeardownWaitsForAStartPastItsCancellationCheck() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }

        for iteration in 0 ..< Self.iterations {
            let publisher = publisher(fixture)
            let gate = Gate()
            let (cancelSeen, cancelContinuation) = AsyncStream<Void>.makeStream()
            // A start that is already past its cancellation check: it ignores the cancel and starts when released.
            let start = Task.detached {
                await withTaskCancellationHandler {
                    await gate.wait()
                } onCancel: {
                    cancelContinuation.yield()
                }
                await publisher.start()
            }
            let parts = try await makeParts(fixture, accountState: publisher, start: start)

            let stopping = Task { await parts.stopAccountState() }
            for await _ in cancelSeen {
                break
            }
            await gate.release()
            await stopping.value
            await start.value

            let started = await publisher.isStarted
            await publisher.stopAndWait()
            XCTAssertFalse(started, "iteration \(iteration): a start past its cancellation check outlived the teardown")
        }
    }

    func testTeardownStopsAPhoneStartThatHadNotRunYet() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }

        for iteration in 0 ..< Self.iterations {
            let publisher = publisher(fixture)
            // The phone branch has no cancellation check at all.
            let start = AccountStateChannel.start(
                publisher,
                linked: false,
                isInitialStateComplete: { false },
                completions: AsyncStream<InitialStateProgress> { $0.finish() }
            )
            let parts = try await makeParts(fixture, accountState: publisher, start: start)

            await parts.stopAccountState()
            await start.value

            let started = await publisher.isStarted
            await publisher.stopAndWait()
            XCTAssertFalse(started, "iteration \(iteration): a phone start that ran after teardown stayed observing")
        }
    }

    func testTeardownOfALinkedWaitEndsWithoutAStart() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let publisher = publisher(fixture)
        // A linked device with no marker waits on a feed that never finishes: the new await must still return.
        let (stream, continuation) = AsyncStream<InitialStateProgress>.makeStream()
        let start = AccountStateChannel.start(
            publisher, linked: true, isInitialStateComplete: { false }, completions: stream
        )
        let parts = try await makeParts(fixture, accountState: publisher, start: start)

        let returned = expectation(description: "stopAccountState returned")
        let stopping = Task {
            await parts.stopAccountState()
            returned.fulfill()
        }
        await fulfillment(of: [returned], timeout: Self.hangBound)
        continuation.finish()
        await stopping.value

        let started = await publisher.isStarted
        await publisher.stopAndWait()
        XCTAssertFalse(started, "a cancelled linked wait started the publisher")
    }
}
