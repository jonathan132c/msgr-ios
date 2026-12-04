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
        XCTAssertEqual(failing.message, "This invite link does not work.")
    }
}
