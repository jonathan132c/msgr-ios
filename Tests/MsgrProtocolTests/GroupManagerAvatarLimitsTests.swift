import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.16-IOS review round 1: the group photo pass is bounded. A photo that keeps failing is retried only after a
/// backoff, never on every refresh (every group send runs one), and a blob over `GroupAvatarCipher`'s cap is refused
/// before it is read or opened.
extension GroupManagerAvatarTests {
    /// One attempt, then nothing until the backoff elapses, then one more, with the delay doubled.
    func testARefreshDoesNotRefetchAFailingPhotoUntilItsBackoffElapses() async throws {
        let rig = try makeRig()
        try rig.serve(state: rig.vector.stateWithAvatar)
        rig.serveBlob(RouteResponse(status: 404))

        try await rig.refreshAndSettle()
        try await rig.refreshAndSettle()
        try await rig.refreshAndSettle()
        XCTAssertEqual(rig.downloads, 1, "every refresh downloaded the failing photo again")

        rig.advance(by: GroupManager.avatarRetryBase)
        try await rig.refreshAndSettle()
        XCTAssertEqual(rig.downloads, 2)
        rig.advance(by: GroupManager.avatarRetryBase)
        try await rig.refreshAndSettle()
        XCTAssertEqual(rig.downloads, 2, "the second failure did not double the delay")
        rig.advance(by: GroupManager.avatarRetryBase)
        try await rig.refreshAndSettle()
        XCTAssertEqual(rig.downloads, 3)
        XCTAssertNil(try rig.groups.avatar(groupID: rig.groupID))
    }

    /// An object declaring more than the cap is refused before its body is read: no photo, the previous one kept, and
    /// the id backs off like any failure.
    func testABlobOverTheCapIsRefusedBeforeItIsRead() async throws {
        let rig = try makeRig()
        let previous = GroupAvatar(jpeg: Data([0xFF, 0xD8, 0x03]), attachmentId: Self.previousId)
        try rig.groups.setAvatar(groupID: rig.groupID, jpeg: previous.jpeg, attachmentId: previous.attachmentId)
        rig.serveBlob(RouteResponse(
            status: 200,
            body: rig.vector.blob,
            headers: ["Content-Length": String(GroupAvatarCipher.maxBlobLength + 1)]
        ))

        let outcome = await rig.manager.refreshAvatar(
            groupID: rig.groupID,
            key: rig.vector.groupKey,
            attachmentId: rig.vector.attachmentId
        )
        let again = await rig.manager.refreshAvatar(
            groupID: rig.groupID,
            key: rig.vector.groupKey,
            attachmentId: rig.vector.attachmentId
        )

        XCTAssertEqual(outcome, .tooLarge)
        XCTAssertEqual(again, .backingOff)
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID), previous, "an oversized blob changed the photo")
    }

    /// The cipher refuses a blob over the cap before copying or decrypting it; the cap is a 32 MiB photo's blob.
    func testTheCipherRefusesABlobOverTheCap() throws {
        let vector = try GroupAvatarCipherTests.Vector.load()
        let oversized = Data(count: GroupAvatarCipher.maxBlobLength + 1)
        XCTAssertThrowsError(try GroupAvatarCipher.openAvatar(
            oversized,
            groupKey: vector.groupKey,
            attachmentId: vector.attachmentId
        ))
        XCTAssertEqual(GroupAvatarCipher.maxBlobLength, 12 + GroupAvatarCipher.maxJPEGLength + 16 * 32)
    }
}
