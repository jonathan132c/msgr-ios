import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.16-IOS: Group info reads its snapshot once, right after the refresh its open runs
/// (`LiveConversationMessaging.groupInfo`). That read must already carry the photo the refresh found — a new one set
/// on desktop, or none after a removal on any client — because Group info never observes the photo token afterwards.
extension GroupManagerAvatarTests {
    /// Red before the fix: `refresh` only scheduled the photo pass, so the first read still had no photo.
    func testGroupInfosFirstReadCarriesTheNewPhoto() async throws {
        let rig = try makeRig()
        try rig.serve(state: rig.vector.stateWithAvatar)
        rig.serveBlob(RouteResponse(status: 200, body: rig.vector.blob))

        try await rig.manager.refreshSettlingAvatar(groupID: rig.groupID)

        let info = try rig.groups.info(conversationID: rig.conversationID, localAci: rig.party.aci)
        XCTAssertEqual(info.avatar, rig.vector.jpeg, "Group info's first read missed the desktop-set photo")
    }

    /// Red before the fix: the first read after the refresh still drew the removed photo.
    func testGroupInfosFirstReadDropsARemovedPhoto() async throws {
        let rig = try makeRig(storedAvatarId: Self.previousId)
        try rig.groups.setAvatar(groupID: rig.groupID, jpeg: Data([0xFF, 0xD8, 0x03]), attachmentId: Self.previousId)
        try rig.serve(state: rig.vector.stateRemoved)

        try await rig.manager.refreshSettlingAvatar(groupID: rig.groupID)

        let info = try rig.groups.info(conversationID: rig.conversationID, localAci: rig.party.aci)
        XCTAssertNil(info.avatar, "Group info's first read still drew the removed photo")
    }
}
