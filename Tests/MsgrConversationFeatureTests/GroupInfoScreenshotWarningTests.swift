import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: the conversation header and the contact profile (one `ConversationHeaderContent`) carry the warning
/// dot only for a direct peer whose stored flag is true — never a group (even with a flag on its snapshot) or Note to
/// Self — and Group info's member rows carry their own flag, defaulting to none.
final class GroupInfoScreenshotWarningTests: XCTestCase {
    private let presenter = ConversationPresenter(
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US")
    )

    private func snapshot(
        id: String = "mara-okafor",
        isGroup: Bool = false,
        allows: Bool
    ) -> ConversationSnapshot {
        ConversationSnapshot(
            id: id,
            title: "Mara Okafor",
            isVerified: false,
            timerSeconds: nil,
            typingSince: nil,
            messages: [],
            isGroup: isGroup,
            peerAllowsScreenshots: allows
        )
    }

    func testTheHeaderOfADirectPeerWithAStoredTrueFlagCarriesTheDot() {
        XCTAssertTrue(presenter.header(for: snapshot(allows: true)).peerAllowsScreenshots)
        XCTAssertFalse(presenter.header(for: snapshot(allows: false)).peerAllowsScreenshots)
    }

    func testAGroupAndNoteToSelfNeverCarryTheDot() {
        XCTAssertFalse(presenter.header(for: snapshot(isGroup: true, allows: true)).peerAllowsScreenshots)
        XCTAssertFalse(
            presenter.header(for: snapshot(id: ConversationStore.noteToSelfID, allows: true)).peerAllowsScreenshots
        )
    }

    func testAGroupMemberRowCarriesItsOwnFlag() {
        let flagged = GroupInfoMember(
            id: "ines",
            name: "Ines Vidal",
            label: nil,
            isAdmin: false,
            isSelf: false,
            allowsScreenshots: true
        )
        let plain = GroupInfoMember(
            id: "priya",
            name: "Priya Nair",
            label: nil,
            isAdmin: false,
            isSelf: false,
            allowsScreenshots: false
        )
        XCTAssertTrue(flagged.allowsScreenshots)
        XCTAssertFalse(plain.allowsScreenshots)
        XCTAssertNotEqual(flagged, plain)
    }

    /// An open Group info follows the stored roster: when a profile fetch flips a member's flag, the observed update
    /// redraws that row's dot without reopening the screen. Red against a model that only reads the group in `load()`.
    @MainActor
    func testAStoredFlagChangeReachesAnOpenGroupInfo() async throws {
        let groups = RecordingGroups(info: GroupInfoFixture.info)
        let (stream, continuation) = AsyncStream.makeStream(of: GroupInfo.self)
        let relayed = expectation(description: "the flagged roster reached the model")
        groups.storedUpdates = stream
        groups.onRelayed = { relayed.fulfill() }
        let model = GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        await model.load()
        let others = try XCTUnwrap(model.info?.members.filter { !$0.isSelf })
        XCTAssertFalse(others.isEmpty)
        XCTAssertFalse(others.contains(where: \.allowsScreenshots), "the fixture starts with no dot")

        let observing = Task { await model.observe() }
        var flagged = GroupInfoFixture.info
        flagged.members = flagged.members.map { member in
            GroupInfoMember(
                id: member.id,
                name: member.name,
                label: member.label,
                isAdmin: member.isAdmin,
                isSelf: member.isSelf,
                allowsScreenshots: !member.isSelf
            )
        }
        continuation.yield(flagged)
        await fulfillment(of: [relayed], timeout: 5)

        let shown = try XCTUnwrap(model.info?.members)
        XCTAssertEqual(shown.map(\.allowsScreenshots), shown.map { !$0.isSelf })
        XCTAssertEqual(model.phase, .ready)
        continuation.finish()
        observing.cancel()
        await observing.value
    }
}
