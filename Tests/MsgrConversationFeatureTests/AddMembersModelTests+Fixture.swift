@testable import MsgrConversationFeature
import Observation
import XCTest

extension AddMembersModelTests {
    func testSearchAndSelectionThroughAddKeepVerificationCandidatesStable() async throws {
        let (model, _) = await makeModel()
        let ids = withObservationTracking {
            model.verificationCandidateIDs
        } onChange: {
            XCTFail("Editing the selection invalidated the verification observer's candidate IDs")
        }
        XCTAssertEqual(ids, Set((AddMembersPeople.recents + AddMembersPeople.contacts).map(\.id)))

        model.query = "jon"
        model.toggle("jonas")
        model.tab = .contacts
        let adding = try XCTUnwrap(model.confirm())
        await adding.value
        XCTAssertEqual(model.added, ["Jonas Reyes"])
        XCTAssertEqual(model.verificationCandidateIDs, ids)
    }

    func testVerificationFollowsTheSameCandidateAcrossTabsAndIncludesLateContacts() async {
        let groups = ScriptedAddGroups(contacts: .notDetermined, verifiedHandles: ["mara", "amir"])
        let (model, _) = await makeModel(groups)
        model.toggle("jonas")
        let recentIDs = model.verificationCandidateIDs
        XCTAssertFalse(recentIDs.contains("amir"))
        await model.observeVerification(for: recentIDs)
        XCTAssertEqual(model.rows.filter(\.isVerified).map(\.id), ["mara"])

        await model.continueWithContacts()
        let allIDs = model.verificationCandidateIDs
        XCTAssertEqual(allIDs, recentIDs.union(["amir"]))
        await model.observeVerification(for: allIDs)
        model.tab = .contacts
        XCTAssertEqual(model.rows.filter(\.isVerified).map(\.id), ["amir", "mara"])
        XCTAssertTrue(model.rows.contains { $0.id == "jonas" && $0.isChecked && !$0.isVerified })
        XCTAssertEqual(groups.calls, ["candidates", "contacts"])
    }

    func testLateSnapshotFromRecentChatsCannotOverwriteContactsVerification() async {
        let groups = ScriptedAddGroups(contacts: .notDetermined)
        let (recents, oldSnapshot) = AsyncStream<Set<String>>.makeStream()
        let (contacts, newSnapshot) = AsyncStream<Set<String>>.makeStream()
        groups.verificationSnapshots = { $0.contains("amir") ? contacts : recents }
        let (model, _) = await makeModel(groups)
        let recentIDs = model.verificationCandidateIDs
        let original = Task { await model.observeVerification(for: recentIDs) }
        oldSnapshot.yield(["mara"])
        await waitUntil("Recent chats marks Mara") { model.rows.contains(where: \.isVerified) }

        await model.continueWithContacts()
        model.tab = .contacts
        let allIDs = model.verificationCandidateIDs
        newSnapshot.yield(["amir"])
        newSnapshot.finish()
        await model.observeVerification(for: allIDs)

        oldSnapshot.yield(["mara"])
        oldSnapshot.finish()
        await original.value
        XCTAssertEqual(model.rows.filter(\.isVerified).map(\.id), ["amir"])
    }

    func testFixtureCandidateFlagsPreserveUsername() async throws {
        let recent = try XCTUnwrap(AddMembersPeople.recents.first { $0.id == "jonas" })
        let contact = try XCTUnwrap(AddMembersPeople.contacts.first { $0.id == recent.id })
        let groups = FixtureGroupManaging(addMembers: AddMembersFixture(
            recents: { [recent] },
            contacts: .matched([contact]),
            memberIDs: []
        ))

        let before = try await groups.addMemberCandidates(conversationID: "group")
        XCTAssertEqual(before.recents, [recent])
        XCTAssertEqual(before.contacts, .matched([contact]))
        let added = try await groups.addMembers([recent.id], conversationID: "group")
        XCTAssertEqual(added, [recent.name])
        let after = try await groups.addMemberCandidates(conversationID: "group")
        let joinedRecent = AddMemberCandidate(
            id: recent.id,
            name: recent.name,
            username: recent.username,
            lastMessagedAt: recent.lastMessagedAt,
            isMember: true
        )
        let joinedContact = AddMemberCandidate(
            id: contact.id,
            name: contact.name,
            username: contact.username,
            lastMessagedAt: contact.lastMessagedAt,
            isMember: true
        )
        XCTAssertEqual(after.recents, [joinedRecent])
        XCTAssertEqual(after.contacts, .matched([joinedContact]))
    }
}
