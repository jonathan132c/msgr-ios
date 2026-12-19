import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

final class InAppBannerNotificationTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?
    private let own = "00000000-0000-4000-8000-000000000001"
    private let peer = "00000000-0000-4000-8000-000000000002"

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        database = nil
        if let directory {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func insert(_ body: String?, conversation: String, kind: MessageKind = .text) throws -> String {
        let id = UUID().uuidString.lowercased()
        try ConversationStore(database: XCTUnwrap(database)).insertMessage(NewMessage(
            id: id, conversationID: conversation, timestamp: 1, body: body, kind: kind,
            senderAci: peer, systemType: kind == .system ? .unsupported : nil
        ))
        return id
    }

    private func metadata(_ id: String, previews: Bool = true) throws -> InAppBannerMessage? {
        try MessageStore(database: XCTUnwrap(database)).inAppBannerMessage(
            messageID: id, localAci: own, previewsOn: previews
        )
    }

    func testCommittedDirectMetadataPreviewMuteAndExtensionMarker() throws {
        let database = try XCTUnwrap(database)
        let conversation = try ConversationStore(database: database).openOrCreateDirectConversation(aci: peer)
        let id = try insert("  Coffee?\n", conversation: conversation)
        let messages = MessageStore(database: database)
        XCTAssertEqual(try metadata(id)?.preview, "Coffee?")
        XCTAssertEqual(try metadata(id)?.conversationID, conversation)
        XCTAssertNil(try metadata(id, previews: false)?.preview)
        XCTAssertFalse(try XCTUnwrap(metadata(id)).isMuted)
        try messages.setMuted(true, conversationID: conversation)
        XCTAssertTrue(try XCTUnwrap(metadata(id)).isMuted)
        try messages.markExtensionNotified(messageIDs: [id])
        XCTAssertTrue(try XCTUnwrap(metadata(id)).extensionNotified)
        XCTAssertNil(try metadata("missing"))
    }

    func testMutedGroupMentionsUseCurrentOwnRosterNameCaseInsensitivelyWithPreviewsOff() throws {
        let database = try XCTUnwrap(database)
        let groups = GroupStore(database: database)
        var group = GroupRecord(
            id: UUID().uuidString, key: Data(count: 32), revision: 1, name: "Tenants Union",
            members: [
                GroupMember(aci: own, role: .member, displayName: "Rowan"),
                GroupMember(aci: peer, role: .admin, displayName: "Ines"),
            ]
        )
        let conversation = try groups.save(group)
        try MessageStore(database: database).setMuted(true, conversationID: conversation)
        let ownMention = try insert("@rOwAn can you open?", conversation: conversation)
        let other = try insert("@Ines can you open?", conversation: conversation)
        XCTAssertTrue(try XCTUnwrap(metadata(ownMention, previews: false)).mentionsSelf)
        XCTAssertNil(try metadata(ownMention, previews: false)?.preview)
        XCTAssertFalse(try XCTUnwrap(metadata(other)).mentionsSelf)
        group.members[0].displayName = "Taylor"
        try groups.save(group)
        XCTAssertFalse(try XCTUnwrap(metadata(ownMention)).mentionsSelf)
        let renamed = try insert("@taylor can you open?", conversation: conversation)
        XCTAssertTrue(try XCTUnwrap(metadata(renamed)).mentionsSelf)
    }

    /// A completed profile fetch for `aci` storing `allowed`, written as `ProfileRefresher` writes one.
    private func recordFlag(_ allowed: Bool, aci: String) throws {
        let database = try XCTUnwrap(database)
        let peers = PeerProfileStore(database: database)
        let key = Data(repeating: 0x5D, count: PeerProfileStore.keyLength)
        try peers.learnProfileKey(aci: aci, key: key)
        let profile = FetchedProfile(name: nil, about: nil, avatar: nil, screenshotsAllowed: allowed)
        XCTAssertTrue(try peers.recordFetch(aci: aci, key: key, profile: profile, now: 1))
    }

    /// MSGR-11.277-IOS: the banner's avatar draws the sender's STORED flag, direct conversations only.
    func testAFlaggedDirectSenderCarriesTheScreenshotFlagAndAnUnflaggedOneDoesNot() throws {
        let database = try XCTUnwrap(database)
        let conversation = try ConversationStore(database: database).openOrCreateDirectConversation(aci: peer)
        let id = try insert("Coffee?", conversation: conversation)
        XCTAssertFalse(try XCTUnwrap(metadata(id)).screenshotsAllowed, "no profile stored yet")

        try recordFlag(true, aci: peer)
        XCTAssertTrue(try XCTUnwrap(metadata(id)).screenshotsAllowed)
        XCTAssertTrue(try XCTUnwrap(metadata(id, previews: false)).screenshotsAllowed, "independent of previews")

        try recordFlag(false, aci: peer)
        XCTAssertFalse(try XCTUnwrap(metadata(id)).screenshotsAllowed)
    }

    func testAGroupWithAFlaggedMemberNeverCarriesTheScreenshotFlag() throws {
        let database = try XCTUnwrap(database)
        try recordFlag(true, aci: peer)
        let group = GroupRecord(
            id: UUID().uuidString, key: Data(count: 32), revision: 1, name: "Tenants Union",
            members: [GroupMember(aci: own, role: .member), GroupMember(aci: peer, role: .admin)]
        )
        let conversation = try GroupStore(database: database).save(group)
        let id = try insert("Hello all", conversation: conversation)
        XCTAssertFalse(try XCTUnwrap(metadata(id)).screenshotsAllowed)
    }

    func testBlankSystemAndOutgoingRowsDoNotExposeText() throws {
        let database = try XCTUnwrap(database)
        let conversations = ConversationStore(database: database)
        let conversation = try conversations.openOrCreateDirectConversation(aci: peer)
        let blank = try insert(" \n ", conversation: conversation)
        let system = try insert(nil, conversation: conversation, kind: .system)
        XCTAssertNil(try metadata(blank)?.preview)
        XCTAssertNil(try metadata(system)?.preview)
        let outgoing = try MessageStore(database: database).insertOutgoing(
            conversationID: conversation, body: "secret", quote: nil, timestamp: 2
        )
        XCTAssertNil(try metadata(outgoing))
        for id in [blank, system, outgoing] {
            XCTAssertEqual(
                try metadata(id)?.preview,
                try MessageStore(database: database).notificationPreview(messageID: id)
            )
        }
    }
}
