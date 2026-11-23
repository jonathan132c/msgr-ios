import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-11.175-IOS: the Send to card's group read runs at most once at a time, so Retry tapped while a read is in
/// flight starts no second read and a stale failure can never overwrite a newer answer.
@MainActor
final class StoryComposerGroupsRetryTests: XCTestCase {
    /// Holds each groups read until `answer`; `onRead` fires as a read starts.
    private actor GroupsGate {
        private(set) var reads = 0
        private var pending: CheckedContinuation<[StoryGroupAudience], Error>?
        private let onRead: @Sendable () -> Void

        init(onRead: @escaping @Sendable () -> Void) {
            self.onRead = onRead
        }

        func read() async throws -> [StoryGroupAudience] {
            reads += 1
            onRead()
            return try await withCheckedThrowingContinuation { pending = $0 }
        }

        func answer(_ groups: [StoryGroupAudience]) {
            pending?.resume(returning: groups)
            pending = nil
        }
    }

    private static let tenants = StoryGroupAudience(
        id: "5E1B8A3C-0D2F-4B6A-9C7E-1F2A3B4C5D6E", name: "Tenants Union", memberCount: 5
    )

    func testRetryWhileAGroupsReadIsInFlightStartsNoSecondRead() async {
        let started = expectation(description: "the first groups read started")
        let gate = GroupsGate { started.fulfill() }
        let model = StoryComposerModel(seams: StoryComposeSeams(post: { _ in }, groups: { try await gate.read() }))

        let first = Task { await model.loadGroups() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(model.isLoadingGroups, "Retry is disabled while the read is in flight")

        await model.loadGroups()
        let reads = await gate.reads
        XCTAssertEqual(reads, 1, "a call while a read is in flight starts no second read")

        await gate.answer([Self.tenants])
        await first.value
        XCTAssertFalse(model.isLoadingGroups)
        XCTAssertFalse(model.groupsFailed)
        XCTAssertEqual(model.groups.map(\.id), [Self.tenants.id])
    }
}
