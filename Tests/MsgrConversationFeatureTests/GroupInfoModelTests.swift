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
        let model = GroupInfoModel(conversationID: "c", groups: FixtureGroupManaging(), mute: .unused)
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
        let model = GroupInfoModel(conversationID: "c", groups: NoopGroupManaging(), mute: .unused)
        await model.load()
        XCTAssertEqual(model.phase, .failed)
    }

    /// MSGR-11.258-IOS: a retry after a failed first load is `.loading` while the read is in flight (the inspector
    /// draws its spinner from it), then `.ready`.
    func testARetryAfterAFailureIsLoadingWhileInFlight() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        groups.failLoads(1)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()
        XCTAssertEqual(model.phase, .failed)
        XCTAssertNil(model.info)

        let gate = DisbandGate()
        groups.loadGate = gate
        let retry = Task { await model.load() }
        await gate.waitForArrival()
        XCTAssertEqual(model.phase, .loading, "a retry in flight still read as failed")
        await gate.release()
        await retry.value

        XCTAssertEqual(model.phase, .ready)
        XCTAssertNotNil(model.info)
        XCTAssertEqual(groups.loadCount, 2)
    }

    /// A reload that already has the group (after an action, or back from Add members) never flips to `.loading`.
    func testAReloadWithTheGroupKeepsItsPhase() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()
        let gate = DisbandGate()
        groups.loadGate = gate
        let reload = Task { await model.load() }
        await gate.waitForArrival()
        XCTAssertEqual(model.phase, .ready)
        await gate.release()
        await reload.value
    }

    func testAnAdminsPermissionPickReachesTheSeamAndReloads() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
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
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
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
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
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
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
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

    /// MSGR-6.5-IOS AC1: Add members follows the `addMembers` permission and the caller's role, never a pending caller.
    func testAddMembersFollowsThePermissionAndTheRole() async {
        struct Case {
            let access: GroupAccess
            let admin: Bool
            var pending = false
            let allowed: Bool
        }
        let cases = [
            Case(access: .members, admin: false, allowed: true),
            Case(access: .members, admin: true, allowed: true),
            Case(access: .admins, admin: true, allowed: true),
            Case(access: .admins, admin: false, allowed: false),
            Case(access: .members, admin: false, pending: true, allowed: false),
            Case(access: .admins, admin: true, pending: true, allowed: false),
        ]
        for item in cases {
            var info = GroupInfoFixture.info
            info.permissions.addMembers = item.access
            info.isAdmin = item.admin
            info.isPending = item.pending
            let label = "\(item.access) admin=\(item.admin) pending=\(item.pending)"
            XCTAssertEqual(info.canAddMembers, item.allowed, label)
            let model = GroupInfoModel(conversationID: "c", groups: RecordingGroups(info: info), mute: .unused)
            await model.load()
            XCTAssertEqual(model.makeAddMembersModel() != nil, item.allowed, label)
        }
    }

    func testAddMembersOpensOnTheGroupsNameCountAndClock() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = GroupInfoModel(
            conversationID: "c",
            groups: RecordingGroups(info: GroupInfoFixture.info),
            mute: .unused,
            now: { now }
        )
        await model.load()
        let add = try XCTUnwrap(model.makeAddMembersModel())
        XCTAssertEqual(add.subtitle, "Tenants Union · 248 members")
        XCTAssertEqual(add.conversationID, "c")
    }

    func testMentionsAndSearchFillTheList() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        groups.found = [GroupMessageMatch(id: "m", sender: "Ines Vidal", text: "@You meeting?")]
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)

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

    /// MSGR-11.258-IOS: how many `groupInfo` reads came in, the next `failLoads` of them throw, and `loadGate` (when
    /// set) holds each at its start until released.
    var loadGate: DisbandGate?
    private var loadFailures = 0
    private var loads = 0

    var loadCount: Int {
        lock.withLock { loads }
    }

    func failLoads(_ count: Int) {
        lock.withLock { loadFailures = count }
    }

    func groupInfo(conversationID _: String) async throws -> GroupInfo {
        let gate = lock.withLock { loadGate }
        await gate?.arrive()
        let outcome: GroupInfo? = lock.withLock {
            loads += 1
            guard loadFailures > 0 else { return info }
            loadFailures -= 1
            return nil
        }
        guard let outcome else { throw GroupActionError.failed }
        return outcome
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

    /// MSGR-33.10-IOS: held at `screenshotGate` (when set) so a test can watch the optimistic state, then recorded.
    var screenshotGate: DisbandGate?

    func setBlockScreenshotters(_ on: Bool, conversationID: String) async throws {
        let gate = lock.withLock { screenshotGate }
        await gate?.arrive()
        try record("screenshot \(on) \(conversationID)") { $0.blockScreenshotters = on }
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

    /// MSGR-33.4-IOS: held at `disbandGate` (when set) so a test can watch the progress state, then recorded.
    var disbandGate: DisbandGate?

    func disband(conversationID: String) async throws {
        let gate = lock.withLock { disbandGate }
        await gate?.arrive()
        try record("disband \(conversationID)")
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

    func addMemberCandidates(conversationID: String) async throws -> AddMemberCandidates {
        try record("candidates \(conversationID)")
        return AddMemberCandidates(recents: [], contacts: .notDetermined)
    }

    func requestContactsAccess(conversationID: String) async -> AddMemberContacts {
        try? record("contacts \(conversationID)")
        return .denied
    }

    func openContactsSettings() async {
        try? record("settings")
    }

    func addMembers(_ memberIDs: [String], conversationID: String) async throws -> [String] {
        try record("add \(memberIDs.joined(separator: ",")) \(conversationID)")
        return memberIDs
    }
}
