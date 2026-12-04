import Foundation
@testable import MsgrAppShell
import MsgrCameraFeature
import XCTest

/// MSGR-31.12-IOS AC4: a scanned group invite opens the preview with Join; once the join lookup answers 410 (the
/// expired link, `GroupFailure.inviteExpired` — pinned at the protocol layer by GroupManagerTests) the preview says
/// the invite has expired and offers NO Join.
@MainActor
final class GroupInvitePreviewTests: XCTestCase {
    private static let linkId = "0123456789abcdef0123456789abcdef"
    private static let groupLink = "https://msgr.example/g/\(linkId)"

    /// The chip's tap opens the preview: the group's name, Join offered, nothing sent yet.
    func testTheChipOpensThePreviewWithJoinAndSendsNothing() async {
        let joining = StubJoining(.pending)
        let actions = CameraQRDoubles.actions(groupInvites: joining)
        let chip = await actions.classifier.chip(for: Self.groupLink)
        XCTAssertEqual(chip.label, "Join Tenants Union")

        let destination = await actions.destination(for: chip)

        guard case let .groupInvite(preview)? = destination else {
            return XCTFail("the chip did not open the group preview")
        }
        XCTAssertEqual(preview.name, "Tenants Union")
        XCTAssertTrue(preview.showsJoin, "the preview offers no Join")
        XCTAssertNil(preview.message)
        XCTAssertEqual(joining.joins, [], "opening the preview joined the group")
    }

    /// An expired invite (the join lookup's 410): "This invite has expired", and Join is gone — and stays gone.
    func testAnExpiredInviteSaysSoAndOffersNoJoin() async {
        let joining = StubJoining(.expired)
        let preview = GroupInvitePreviewModel(linkId: Self.linkId, name: "Tenants Union", joining: joining)

        await preview.join()

        XCTAssertEqual(preview.state, .expired)
        XCTAssertEqual(preview.message, "This invite has expired")
        XCTAssertFalse(preview.showsJoin, "an expired invite still offers Join")
        await preview.join()
        XCTAssertEqual(joining.joins, [Self.linkId], "an expired invite was looked up again")
    }

    /// A good link: exactly one join per tap; a pending answer says so and Join goes; a failure offers Join again.
    func testJoinSendsOneLookupAndFollowsTheAnswer() async {
        let pending = StubJoining(.pending)
        let preview = GroupInvitePreviewModel(linkId: Self.linkId, name: nil, joining: pending)
        XCTAssertEqual(preview.name, "Group")

        await preview.join()

        XCTAssertEqual(pending.joins, [Self.linkId])
        XCTAssertEqual(preview.message, "Waiting for an admin to approve")
        XCTAssertFalse(preview.showsJoin)

        let failing = GroupInvitePreviewModel(linkId: Self.linkId, name: nil, joining: StubJoining(.failed))
        await failing.join()
        XCTAssertTrue(failing.showsJoin, "a failed join does not offer Join again")
        XCTAssertEqual(failing.message, "Couldn't join the group. Check your connection and try again.")
    }

    /// While the join is in flight the preview says so in place of Join, then shows the answer.
    func testAJoinInFlightShowsProgress() async {
        let held = HeldJoining(entered: expectation(description: "the join lookup started"))
        let preview = GroupInvitePreviewModel(linkId: Self.linkId, name: nil, joining: held)

        let join = Task { await preview.join() }
        await fulfillment(of: [held.entered], timeout: 5)

        XCTAssertEqual(preview.state, .joining)
        XCTAssertEqual(preview.message, "Joining the group…")
        XCTAssertFalse(preview.showsJoin, "Join is offered while a join is in flight")
        held.answer(.joined)
        await join.value
        XCTAssertEqual(preview.message, "You joined the group")
    }
}

/// A join lookup that holds its answer until `answer` is called, fulfilling `entered` once it was asked.
private final class HeldJoining: GroupInviteJoining, @unchecked Sendable {
    let entered: XCTestExpectation
    private let lock = NSLock()
    private var pending: CheckedContinuation<GroupInviteJoinResult, Never>?

    init(entered: XCTestExpectation) {
        self.entered = entered
    }

    func join(linkId _: String) async -> GroupInviteJoinResult {
        await withCheckedContinuation { continuation in
            lock.withLock { pending = continuation }
            entered.fulfill()
        }
    }

    func answer(_ result: GroupInviteJoinResult) {
        let continuation = lock.withLock {
            defer { pending = nil }
            return pending
        }
        continuation?.resume(returning: result)
    }
}
