import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-6.3-IOS: GroupInfoModel over a recording seam — every action goes through `GroupManaging`, admins-only actions
/// do nothing for a member, the screen reloads after each action, and a failure (the conflict from AC4's second 409
/// included) is shown.
@MainActor
final class GroupInfoModelTests: XCTestCase {
    func testLoadShowsTheArtboardGroup() async {
        let model = GroupInfoModel(conversationID: "c", groups: FixtureGroupManaging())
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.name, "Tenants Union")
        XCTAssertEqual(model.initials, "TU")
        XCTAssertEqual(model.memberLine, "248 members · Building updates and meeting notes")
        XCTAssertEqual(model.inviteLinkValue, "Admin approval on")
        XCTAssertEqual(model.timerValue, "4 weeks")
        XCTAssertEqual(model.permissionRows.map(\.value), ["Admins only", "All members", "All members", "Admins only"])
    }

    func testAnUnloadableGroupFails() async {
        let model = GroupInfoModel(conversationID: "c", groups: NoopGroupManaging())
        await model.load()
        XCTAssertEqual(model.phase, .failed)
    }

    func testAnAdminsPermissionPickReachesTheSeamAndReloads() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        let model = GroupInfoModel(conversationID: "c", groups: groups)
        await model.load()

        XCTAssertNil(model.setPermission(.editInfo, to: .admins), "re-picking the current value acted")
        await model.setPermission(.pinMessages, to: .members)?.value

        XCTAssertEqual(groups.calls, ["permission pinMessages members c"])
        XCTAssertEqual(model.permissionRows.last?.value, "All members", "the screen did not reload")
    }

    func testAMemberCannotChangeAdminsOnlyThings() async {
        var info = GroupInfoFixture.info
        info.isAdmin = false
        info.requests = [GroupInfoMember(id: "p", name: "Priya Nair", label: nil, isAdmin: false, isSelf: false)]
        let groups = RecordingGroups(info: info)
        let model = GroupInfoModel(conversationID: "c", groups: groups)
        await model.load()

        XCTAssertNil(model.setPermission(.pinMessages, to: .members))
        XCTAssertNil(model.setInviteLink(enabled: false))
        XCTAssertNil(model.approve(info.requests[0]))
        XCTAssertNil(model.saveEdit(name: "X", description: ""))
        XCTAssertEqual(groups.calls, [])
    }

    func testRequestsInviteLinkEditTimerAndLeaveGoThroughTheSeam() async {
        var info = GroupInfoFixture.info
        let priya = GroupInfoMember(id: "p", name: "Priya Nair", label: nil, isAdmin: false, isSelf: false)
        info.requests = [priya]
        let groups = RecordingGroups(info: info)
        let model = GroupInfoModel(conversationID: "c", groups: groups)
        await model.load()

        await model.approve(priya)?.value
        await model.reject(priya)?.value
        await model.setInviteLink(enabled: false)?.value
        await model.setInviteApproval(false)?.value
        XCTAssertNil(model.saveEdit(name: "   ", description: "x"), "a blank name was saved")
        await model.saveEdit(name: " Tenants Union West ", description: " Notes ")?.value
        let timer = model.makeTimerModel()
        XCTAssertEqual(timer.selectedSeconds, 2_419_200)
        await timer.select(.preset(604_800))?.value
        await model.leave().value

        XCTAssertEqual(groups.calls, [
            "approve p c", "reject p c", "link false c", "approval false c", "rename Tenants Union West|Notes c",
            "timer 604800 c", "leave c",
        ])
        XCTAssertTrue(model.didLeave)
    }

    func testAFailedActionIsShownAndClearedByTheNext() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        let model = GroupInfoModel(conversationID: "c", groups: groups)
        await model.load()

        groups.failNext(with: GroupActionError.conflict)
        await model.setPermission(.pinMessages, to: .members)?.value
        XCTAssertEqual(model.failureText, "The group changed while you were editing. Try again.")

        groups.failNext(with: GroupActionError.failed)
        await model.setInviteApproval(false)?.value
        XCTAssertEqual(model.failureText, "Could not update the group. Try again.")

        await model.setInviteApproval(false)?.value
        XCTAssertNil(model.failureText)
    }

    func testMentionsAndSearchFillTheList() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        groups.found = [GroupMessageMatch(id: "m", sender: "Ines Vidal", text: "@You meeting?")]
        let model = GroupInfoModel(conversationID: "c", groups: groups)

        await model.showMentions().value
        XCTAssertEqual(model.matchList, .mentions)
        XCTAssertEqual(model.matches.map(\.text), ["@You meeting?"])

        model.showSearch()
        XCTAssertEqual(model.matches, [])
        XCTAssertNil(model.runSearch(), "a blank query searched")
        model.searchQuery = "meeting"
        await model.runSearch()?.value
        XCTAssertEqual(model.matches.count, 1)
        XCTAssertEqual(groups.calls, ["mentions c", "search meeting c"])
    }
}

/// A `GroupManaging` that records every call (as a short string) and serves a mutable `GroupInfo`.
final class RecordingGroups: GroupManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var info: GroupInfo
    private var recorded: [String] = []
    private var failure: (any Error)?
    var found: [GroupMessageMatch] = []

    init(info: GroupInfo) {
        self.info = info
    }

    var calls: [String] {
        lock.withLock { recorded }
    }

    func failNext(with error: any Error) {
        lock.withLock { failure = error }
    }

    private func record(_ call: String, _ change: (inout GroupInfo) -> Void = { _ in }) throws {
        let error: (any Error)? = lock.withLock {
            recorded.append(call)
            defer { failure = nil }
            if failure == nil {
                change(&info)
            }
            return failure
        }
        if let error {
            throw error
        }
    }

    func groupInfo(conversationID _: String) async throws -> GroupInfo {
        lock.withLock { info }
    }

    func setPermission(_ kind: GroupPermissionKind, to access: GroupAccess, conversationID: String) async throws {
        try record("permission \(kind.rawValue) \(access.rawValue) \(conversationID)") { info in
            if kind == .pinMessages {
                info.permissions.pinMessages = access
            }
        }
    }

    func setInviteLink(enabled: Bool, conversationID: String) async throws {
        try record("link \(enabled) \(conversationID)")
    }

    func setInviteApproval(_ required: Bool, conversationID: String) async throws {
        try record("approval \(required) \(conversationID)")
    }

    func approve(memberID: String, conversationID: String) async throws {
        try record("approve \(memberID) \(conversationID)")
    }

    func reject(memberID: String, conversationID: String) async throws {
        try record("reject \(memberID) \(conversationID)")
    }

    func setTimer(seconds: Int, conversationID: String) async throws {
        try record("timer \(seconds) \(conversationID)")
    }

    func rename(name: String, description: String, conversationID: String) async throws {
        try record("rename \(name)|\(description) \(conversationID)")
    }

    func leave(conversationID: String) async throws {
        try record("leave \(conversationID)")
    }

    func memberNames(conversationID _: String) async throws -> [String] {
        lock.withLock { info.members.filter { !$0.isSelf }.map(\.name) }
    }

    func search(conversationID: String, query: String) async throws -> [GroupMessageMatch] {
        try record("search \(query) \(conversationID)")
        return found
    }

    func mentions(conversationID: String) async throws -> [GroupMessageMatch] {
        try record("mentions \(conversationID)")
        return found
    }
}
