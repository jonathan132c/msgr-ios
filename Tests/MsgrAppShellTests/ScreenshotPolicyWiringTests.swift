import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrDesign
import MsgrProtocol
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-33.10-IOS: the shell's halves of the screenshot requirement — the live seam maps a 403 on the group PATCH to
/// the screen's `.notAllowed` ("Only admins can change this", never the generic failure) and the stored group to the
/// screen's switch; the environment action a locked chat's button runs defaults to nothing outside the shell (and the
/// default Block screenshots is ON, so nothing is ever locked there).
@MainActor
final class ScreenshotPolicyWiringTests: XCTestCase {
    func testA403OnTheGroupPatchReachesTheScreenAsNotAllowed() {
        XCTAssertEqual(LiveConversationMessaging.actionError(GroupFailure.forbidden), .notAllowed)
        XCTAssertEqual(LiveConversationMessaging.actionError(GroupFailure.network), .failed)
        XCTAssertEqual(LiveConversationMessaging.actionError(GroupFailure.revisionConflict), .conflict)
    }

    func testTheStoredGroupFlagMapsToTheScreensInfo() throws {
        let base = try XCTUnwrap(URL(string: "https://chat.example"))
        func snapshot(blocks: Bool) -> GroupInfoSnapshot {
            GroupInfoSnapshot(
                groupID: "g", conversationID: "c", name: "Tenants", description: "", timerSeconds: 0,
                permissions: .defaults, inviteLinkId: nil, inviteLinkApproval: false, membership: .member,
                members: [GroupMemberSnapshot(memberID: "me", name: nil, label: nil, role: .admin, isSelf: true)],
                blockScreenshotters: blocks
            )
        }

        XCTAssertTrue(LiveConversationMessaging.info(snapshot(blocks: true), baseURL: base).blockScreenshotters)
        XCTAssertFalse(LiveConversationMessaging.info(snapshot(blocks: false), baseURL: base).blockScreenshotters)
    }

    /// Opening a group refreshes it at most once per window, per group; a failed refresh is retried on the next open.
    func testTheGroupOpenRefreshIsThrottledPerGroup() {
        var gate = GroupOpenRefreshGate()
        let start = ContinuousClock.now
        XCTAssertTrue(gate.isDue(groupID: "g", now: start))

        gate.record(groupID: "g", at: start)
        XCTAssertFalse(gate.isDue(groupID: "g", now: start), "a reopen refreshed the group again")
        XCTAssertFalse(gate.isDue(groupID: "g", now: start + GroupOpenRefreshGate.staleAfter - .seconds(1)))
        XCTAssertTrue(gate.isDue(groupID: "other", now: start), "one group's refresh throttled another")
        XCTAssertTrue(gate.isDue(groupID: "g", now: start + GroupOpenRefreshGate.staleAfter))

        gate.forget(groupID: "g")
        XCTAssertTrue(gate.isDue(groupID: "g", now: start), "a failed refresh was not retried")
    }

    func testTheEnvironmentDefaultsFailSafe() {
        let environment = EnvironmentValues()

        XCTAssertTrue(environment.msgrBlockScreenshots, "outside the shell a screen must stay protected, never locked")
        environment.msgrEnableBlockScreenshots() // the default does nothing and must not crash
    }
}
