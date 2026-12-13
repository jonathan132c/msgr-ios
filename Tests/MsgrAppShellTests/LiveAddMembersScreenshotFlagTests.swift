import Foundation
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: the live Add members seam reads each candidate's stored screenshot flag into both lists, so the
/// picker's rows draw the dot from the same `peer_profiles` column as every other surface. Red without the seam's
/// read: every candidate arrives unflagged.
@MainActor
final class LiveAddMembersScreenshotFlagTests: XCTestCase {
    private typealias Seam = AddMembersSeamFixture

    func testRecentAndContactCandidatesCarryTheirStoredFlag() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }
        let peers = PeerProfileStore(database: seam.fixture.database)
        let key = Data(repeating: 9, count: PeerProfileStore.keyLength)
        for aci in [seam.mara, seam.amir] {
            try peers.learnProfileKey(aci: aci, key: key)
            XCTAssertTrue(try peers.recordFetch(
                aci: aci,
                key: key,
                profile: FetchedProfile(name: nil, about: nil, avatar: nil, screenshotsAllowed: true),
                now: 5000
            ))
        }

        let candidates = try await seam.live.addMemberCandidates(conversationID: Seam.conversationID)
        XCTAssertEqual(
            candidates.recents.map(\.allowsScreenshots),
            [true, false, false],
            "only Mara (recent, flagged) carries the dot"
        )

        let contacts = await seam.live.requestContactsAccess(conversationID: Seam.conversationID)
        guard case let .matched(found) = contacts else {
            return XCTFail("Contacts did not match: \(contacts)")
        }
        XCTAssertEqual(found.map(\.allowsScreenshots), [true], "Amir (contact, flagged) lost the dot")
    }
}
