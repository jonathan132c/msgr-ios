import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-33.4-IOS AC2 / AC4 (and AC3's progress + return) over GroupInfoModel with a recording fake seam: only an admin
/// can disband; the alert carries the ticket's exact copy; Cancel calls nothing; a confirmed disband shows progress
/// while the seam runs and then returns to the chat list; a 403 and a network failure each show their own text, and
/// nothing is called again or changed.
@MainActor
final class GroupInfoDisbandTests: XCTestCase {
    private func loadedModel(admin: Bool = true) async -> (GroupInfoModel, RecordingGroups) {
        var info = GroupInfoFixture.info
        info.isAdmin = admin
        let groups = RecordingGroups(info: info)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()
        return (model, groups)
    }

    func testOnlyAnAdminCanDisband() async {
        let (admin, _) = await loadedModel(admin: true)
        XCTAssertTrue(admin.canDisband)

        let (member, groups) = await loadedModel(admin: false)
        XCTAssertFalse(member.canDisband, "a plain member is offered Disband group")
        member.requestDisband()
        XCTAssertFalse(member.isConfirmingDisband)
        XCTAssertNil(member.disband(), "a plain member disbanded")
        XCTAssertEqual(groups.calls, [])
    }

    func testTheAlertCarriesTheExactCopy() async {
        let (model, _) = await loadedModel()

        model.requestDisband()

        XCTAssertTrue(model.isConfirmingDisband)
        XCTAssertEqual(model.disbandTitle, "Disband Tenants Union?")
        XCTAssertEqual(
            GroupInfoPresenter.disbandMessage,
            "This deletes the group and all of its messages and media from every member's devices. "
                + "This can't be undone."
        )
        XCTAssertEqual(GroupInfoPresenter.cancel, "Cancel")
        XCTAssertEqual(GroupInfoPresenter.disbandConfirm, "Disband")
        XCTAssertEqual(GroupInfoPresenter.disband, "Disband group")
    }

    func testCancelLeavesTheGroupAndCallsNothing() async {
        let (model, groups) = await loadedModel()

        model.requestDisband()
        model.cancelDisband()

        XCTAssertFalse(model.isConfirmingDisband)
        XCTAssertFalse(model.isDisbanding)
        XCTAssertFalse(model.didDisband)
        XCTAssertNotNil(model.info, "the group left the screen")
        XCTAssertEqual(groups.calls, [], "Cancel reached the seam (the only way to the network)")
    }

    func testAConfirmedDisbandShowsProgressThenReturnsToTheChatList() async throws {
        let (model, groups) = await loadedModel()
        let gate = DisbandGate()
        groups.disbandGate = gate

        model.requestDisband()
        let task = try XCTUnwrap(model.disband())
        XCTAssertFalse(model.isConfirmingDisband, "the alert stayed up")
        await gate.waitForArrival()
        XCTAssertTrue(model.isDisbanding, "no progress while the disband runs")
        XCTAssertNil(model.disband(), "a second disband started while one runs")
        await gate.release()
        await task.value

        XCTAssertFalse(model.isDisbanding)
        XCTAssertTrue(model.didDisband, "the screen does not return to the chat list")
        XCTAssertNil(model.failureText)
        XCTAssertEqual(groups.calls, ["disband c"])
    }

    func testAForbiddenDisbandShowsTheAdminTextAndChangesNothing() async {
        let (model, groups) = await loadedModel()
        groups.failNext(with: GroupActionError.notAllowed)

        model.requestDisband()
        await model.disband()?.value

        XCTAssertEqual(model.failureText, "Only admins can disband this group")
        XCTAssertFalse(model.didDisband)
        XCTAssertFalse(model.isDisbanding)
        XCTAssertEqual(model.name, "Tenants Union", "the group left the screen")
        XCTAssertEqual(groups.calls, ["disband c"])
    }

    func testANetworkFailureShowsTheRetryTextAndChangesNothing() async {
        let (model, groups) = await loadedModel()
        groups.failNext(with: GroupActionError.failed)

        model.requestDisband()
        await model.disband()?.value

        XCTAssertEqual(model.failureText, "Couldn't disband the group. Try again.")
        XCTAssertNotEqual(model.failureText, GroupInfoPresenter.failedText, "the generic failure text was reused")
        XCTAssertFalse(model.didDisband)
        XCTAssertEqual(model.name, "Tenants Union")
        XCTAssertEqual(groups.calls, ["disband c"])
    }

    func testTheFailureTextIsChosenByTheErrorAlone() {
        let text = GroupInfoPresenter.disbandFailureText
        XCTAssertEqual(text(GroupActionError.notAllowed), "Only admins can disband this group")
        XCTAssertEqual(text(GroupActionError.failed), "Couldn't disband the group. Try again.")
        XCTAssertEqual(text(GroupActionError.conflict), "Couldn't disband the group. Try again.")
        XCTAssertEqual(text(URLError(.notConnectedToInternet)), "Couldn't disband the group. Try again.")
    }
}

/// Holds `RecordingGroups.disband` until `release()`; `waitForArrival()` returns once the call is parked there — the
/// effect's own signal, never a sleep.
actor DisbandGate {
    private var arrived = false
    private var released = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func arrive() async {
        arrived = true
        arrivalWaiters.forEach { $0.resume() }
        arrivalWaiters = []
        guard !released else { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitForArrival() async {
        guard !arrived else { return }
        await withCheckedContinuation { arrivalWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
