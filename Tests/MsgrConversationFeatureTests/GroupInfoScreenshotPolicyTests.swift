import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import XCTest

/// MSGR-33.10-IOS AC3 over the Group info view model: a member sees the "Require screenshot blocking" switch disabled
/// with "Only admins can change this" and can change nothing; an admin's switch is optimistic while the PATCH is in
/// flight, and on a 403 (or any failure) reverts to the stored value and shows "Only admins can change this" (generic
/// copy for any other failure). The in-flight state is held on the fake's own gate, never a sleep.
@MainActor
final class GroupInfoScreenshotPolicyTests: XCTestCase {
    func testAMemberSeesTheSwitchDisabledWithTheFootnoteAndCanChangeNothing() async {
        var info = GroupInfoFixture.info
        info.isAdmin = false
        let groups = RecordingGroups(info: info)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()

        XCTAssertFalse(model.canChangeScreenshotRequirement)
        XCTAssertNil(model.setBlockScreenshotters(true), "a member's switch acted")
        XCTAssertEqual(groups.calls, [], "a member's switch reached the seam")
        XCTAssertFalse(model.screenshotToggleOn)
        XCTAssertEqual(GroupInfoPresenter.adminOnlyChangeText, "Only admins can change this")
        XCTAssertEqual(GroupInfoPresenter.screenshotToggleTitle, "Require screenshot blocking")
        XCTAssertEqual(GroupInfoPresenter.screenshotToggleIdentifier, "group-screenshot-requirement")
        XCTAssertEqual(GroupInfoPresenter.screenshotFootnoteIdentifier, "group-screenshot-requirement-footnote")
        // The shared switch style never dims, so the disabled row's label is what shows it is read-only.
        XCTAssertEqual(GroupInfoStyle.rowLabelColor(isDisabled: true), MsgrColor.muted)
        XCTAssertEqual(GroupInfoStyle.rowLabelColor(isDisabled: false), MsgrColor.text)
    }

    func testAPendingAdminCannotChangeIt() async {
        var info = GroupInfoFixture.info
        info.isPending = true
        let groups = RecordingGroups(info: info)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()

        XCTAssertFalse(model.canChangeScreenshotRequirement)
        XCTAssertNil(model.setBlockScreenshotters(true))
        XCTAssertEqual(groups.calls, [])
    }

    func testAnAdminsSwitchIsOptimisticWhileInFlightThenFollowsTheStore() async {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        let gate = DisbandGate()
        groups.screenshotGate = gate
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()
        XCTAssertTrue(model.canChangeScreenshotRequirement)
        XCTAssertFalse(model.screenshotToggleOn)

        let task = model.setBlockScreenshotters(true)
        await gate.waitForArrival()

        XCTAssertTrue(model.screenshotToggleOn, "the switch did not show the requested value while in flight")
        XCTAssertNil(model.failureText)
        await gate.release()
        await task?.value

        XCTAssertEqual(groups.calls, ["screenshot true c"])
        XCTAssertTrue(model.screenshotToggleOn)
        XCTAssertNil(model.screenshotOverride, "the stored value must take over once the call returned")
        XCTAssertEqual(model.info?.blockScreenshotters, true)
        XCTAssertNil(model.failureText)
    }

    /// AC3: the client answers 403 → the switch reverts and "Only admins can change this" is shown.
    func testAnAdminWhoGetsA403RevertsAndSeesOnlyAdminsCanChangeThis() async {
        let groups = FixtureGroupManaging(screenshotOutcome: .notAllowed)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()
        XCTAssertFalse(model.screenshotToggleOn)

        await model.setBlockScreenshotters(true)?.value

        XCTAssertFalse(model.screenshotToggleOn, "the switch did not revert")
        XCTAssertNil(model.screenshotOverride)
        XCTAssertEqual(model.failureText, "Only admins can change this")
        XCTAssertEqual(model.info?.blockScreenshotters, false)
    }

    func testAnyOtherFailureRevertsAndUsesTheGenericText() async {
        let groups = FixtureGroupManaging(screenshotOutcome: .failed)
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()

        await model.setBlockScreenshotters(true)?.value

        XCTAssertFalse(model.screenshotToggleOn)
        XCTAssertEqual(model.failureText, GroupInfoPresenter.failedText)
    }

    func testTheFixtureAppliesTheSwitchWhenNothingIsScripted() async {
        let model = GroupInfoModel(conversationID: "c", groups: FixtureGroupManaging(), mute: .unused)
        await model.load()

        await model.setBlockScreenshotters(true)?.value

        XCTAssertTrue(model.screenshotToggleOn)
        XCTAssertEqual(model.info?.blockScreenshotters, true)
    }
}
