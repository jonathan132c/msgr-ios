import Foundation
@testable import MsgrAppShell
import MsgrChatsFeature
@testable import MsgrConversationFeature
@testable import MsgrStorage
import XCTest

extension LiveAddMembersSeamTests {
    func testVerificationRecoversFromAReadFailureForTheSameCandidate() async throws {
        let seam = try AddMembersSeamFixture.make()
        defer { seam.fixture.remove() }
        try seam.fixture.seedBadgeIdentity(aci: seam.mara)
        try seam.fixture.setBadgeVerified(true, aci: seam.mara)
        let candidates = try await seam.live.addMemberCandidates(conversationID: AddMembersSeamFixture.conversationID)
        let mara = try XCTUnwrap(candidates.recents.first { $0.name == "Mara Okafor" })
        var handles: Set<String>?
        var published: [Set<String>] = []
        let observation = Task {
            await seam.live.observeVerifiedMemberHandles(for: [mara.id]) {
                handles = $0
                published.append($0)
            }
        }
        defer { observation.cancel() }
        _ = try await eventually("initial verified handle") { handles == [mara.id] ? true : nil }

        // Trigger the tracked read at commit while its table is unavailable. Preserve the verified rows for recovery.
        let queue = seam.fixture.database.queue
        try await queue.write { db in
            try db.execute(sql: "UPDATE identity_keys SET trust = trust")
            try db.execute(sql: "ALTER TABLE identity_keys RENAME TO unavailable_identity_keys")
        }
        _ = try await eventually("failed read clears the handle") { handles == [] ? true : nil }
        try await queue.write { db in
            try db.execute(sql: "ALTER TABLE unavailable_identity_keys RENAME TO identity_keys")
        }
        _ = try await eventually("recovered read restores the same handle") { handles == [mara.id] ? true : nil }
        let repeatedClears = zip(published, published.dropFirst()).filter { $0.isEmpty && $1.isEmpty }
        XCTAssertTrue(repeatedClears.isEmpty, "a run of failed reads republished the cleared state: \(published)")
    }

    func testVerificationOnlyPublishesRequestedCandidateHandles() async throws {
        let seam = try AddMembersSeamFixture.make()
        defer { seam.fixture.remove() }
        for peer in [seam.mara, seam.bob, seam.blocked] {
            try seam.fixture.seedBadgeIdentity(aci: peer)
            try seam.fixture.setBadgeVerified(true, aci: peer)
        }
        let candidates = try await seam.live.addMemberCandidates(conversationID: AddMembersSeamFixture.conversationID)
        let mara = try XCTUnwrap(candidates.recents.first { $0.name == "Mara Okafor" })
        XCTAssertTrue(candidates.recents.contains { $0.name == "Bob Lee" })
        var published: Set<String>?
        let observation = Task {
            await seam.live.observeVerifiedMemberHandles(for: [mara.id, seam.blocked]) { published = $0 }
        }
        defer { observation.cancel() }

        let handles = try await eventually("verification for the requested candidates") { published }
        XCTAssertEqual(handles, [mara.id], "an unrequested or unknown candidate received a verification handle")
    }

    func testBothPickerTabsFollowVerificationIndependentlyOfSelectionAndMembership() async throws {
        let seam = try AddMembersSeamFixture.make()
        defer { seam.fixture.remove() }
        seam.contacts.found.append(DiscoveredContact(aci: seam.mara, displayName: "Mara", contactName: "Mara"))
        try seam.fixture.seedBadgeIdentity(aci: seam.mara)
        try seam.fixture.setBadgeVerified(true, aci: seam.mara)
        // Bob already belongs to the group and only his first device was verified.
        try seam.fixture.seedBadgeIdentity(aci: seam.bob)
        try seam.fixture.setBadgeVerified(true, aci: seam.bob)
        try seam.fixture.seedBadgeIdentity(aci: seam.bob, deviceID: 2)
        let model = AddMembersModel(
            conversationID: AddMembersSeamFixture.conversationID,
            groupName: "Friends",
            memberCount: 2,
            groups: seam.live
        )
        await model.load()
        let candidateIDs = model.verificationCandidateIDs
        let observation = Task { await model.observeVerification(for: candidateIDs) }
        defer { observation.cancel() }
        let mara = try await eventually("verified recent chat") { model.rows.first(where: \.isVerified) }
        XCTAssertEqual(mara.name, "Mara Okafor")
        let size = CGSize(width: 390, height: AddMembersStyle.rowHeight)
        let side = AddMembersStyle.avatarSize
        let avatar = CGRect(x: AddMembersStyle.screenPadding, y: (size.height - side) / 2, width: side, height: side)
        func renderMara() throws -> AccentRender {
            let row = try XCTUnwrap(model.rows.first { $0.id == mara.id })
            return try render(row, size: size)
        }
        let other = try XCTUnwrap(model.rows.first { $0.name == "Unknown" })
        model.toggle(other.id)
        let bob = try XCTUnwrap(model.rows.first(where: \.isMember))
        let selected = try XCTUnwrap(model.rows.first { $0.id == other.id })
        XCTAssertTrue(bob.isChecked && selected.isChecked)
        try assertPlain(bob, size: size, avatar: avatar, name: "member-with-mixed-trust")
        try assertPlain(selected, size: size, avatar: avatar, name: "selected-unverified")
        let recent = try renderMara()
        model.tab = .contacts
        let keyless = try XCTUnwrap(model.rows.first { $0.name == "Amir Nasser" })
        try assertPlain(keyless, size: size, avatar: avatar, name: "keyless-contact")
        let contact = try renderMara()
        try seam.fixture.setBadgeVerified(false, aci: seam.mara)
        _ = try await eventually("trust removed from the visible Contacts row") {
            model.rows.first { $0.id == mara.id && !$0.isVerified }
        }
        try BadgeSnapshot.assertPicker(contact, plain: renderMara(), avatar: avatar, name: "add-members-contacts")
        model.tab = .recent
        try BadgeSnapshot.assertPicker(recent, plain: renderMara(), avatar: avatar, name: "add-members-recent")
        XCTAssertTrue(model.selection.contains(other.id))
        XCTAssertEqual(seam.contacts.lookupCount, 1)
    }

    private func render(_ row: AddMembersRow, size: CGSize) throws -> AccentRender {
        try AccentRender.draw(AddMembersRowView(row: row, action: {}), size: size, scheme: .light)
    }

    private func assertPlain(_ row: AddMembersRow, size: CGSize, avatar: CGRect, name: String) throws {
        XCTAssertFalse(row.isVerified, name)
        let image = try render(row, size: size)
        try BadgeSnapshot.save(image, as: "add-members-\(name)")
        try BadgeSnapshot.assertPlainAvatar(image, avatar: avatar, name: name)
    }
}
