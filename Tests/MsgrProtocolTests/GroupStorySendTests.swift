import Foundation
import LibSignalClient
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-23.15-IOS: a group story over the REAL group send path. Alice holds a group with Bob and Carol; her story goes
/// through `sendGroupStory` → `submitGroup` → ONE `PUT /groups/{id}/messages` whose items are envelope type `story`,
/// never a 1:1 story envelope; what a member decrypts is MSGR-23.14-IOS's story document with `groupId`, byte for byte
/// in the content-schema vector order; and Bob's PRODUCTION `EnvelopeProcessor` stores it as that group's story.
final class GroupStorySendTests: XCTestCase {
    private static let text = ContentDocument.StoryText(body: "Rally at noon", background: "#3E6B14", font: "display")
    private static let link = "https://example.org/rally"

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice's sender over her own stores, its clock pinned to the story fixture's `now`.
    private func alice(_ group: GroupScenario) -> MessageSender {
        MessageSender(
            store: group.alice.party.party.store,
            messages: group.alice.party.messages,
            client: group.alice.party.server.client,
            clock: PreKeyClock { Date(timeIntervalSince1970: TimeInterval(StoryFixture.now) / 1000) }
        )
    }

    /// The story document's bytes in the docs/content-schema.md story field order (`story-text` + `groupId` last).
    private func expectedDocument(groupID: String) -> Data {
        Data((#"{"v":1,"kind":"story","timestamp":\#(StoryFixture.now),"#
                + ##""text":{"body":"Rally at noon","background":"#3E6B14","font":"display"},"##
                + #""link":{"url":"https://example.org/rally"},"groupId":"\#(groupID)"}"#).utf8)
    }

    /// Every 1:1 batch Alice sent to `member`, as item types.
    private func oneToOneTypes(_ group: GroupScenario, to member: GroupScenarioMember) throws -> [String] {
        try group.alice.party.batches(to: member.party.aci).flatMap { $0.messages.map(\.type) }
    }

    private func groupBatches(_ group: GroupScenario) -> Int {
        group.alice.party.server.requests(group.putGroupMessages).count
    }

    /// What `member` decrypts from the last group batch (its 1:1 envelopes processed first), padding removed.
    private func decryptLastBatch(_ group: GroupScenario, as member: GroupScenarioMember) async throws -> Data {
        for envelope in try group.oneToOneEnvelopes(to: member) {
            _ = try await member.party.processor.process(envelope)
        }
        let batch = try group.lastBatch()
        let content = try XCTUnwrap(batch.messages.first { $0.destinationAci == member.party.aci }?.content)
        return try ContentPadding.unpad(Data(groupDecrypt(
            content,
            from: ProtocolAddress(name: group.alice.party.aci, deviceId: UInt32(group.alice.party.deviceId)),
            store: member.party.party.store,
            context: NullContext()
        )))
    }

    /// AC1: one group send with the group's id, every item envelope type `story`, and no 1:1 story envelope.
    func testAGroupStoryIsOneGroupBatchOfStoryItemsAndNoOneToOneStory() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let batchesBefore = groupBatches(group)

        let timestamp = try await alice(group)
            .sendGroupStory(text: Self.text, link: Self.link, groupID: group.id, groups: group.alice.groups)

        XCTAssertEqual(timestamp, StoryFixture.now)
        XCTAssertEqual(groupBatches(group), batchesBefore + 1, "the story did not go as ONE group batch")
        let batch = try group.lastBatch()
        XCTAssertEqual(batch.timestamp, StoryFixture.now)
        XCTAssertEqual(Set(batch.messages.map(\.destinationAci)), [group.bob.party.aci, group.carol.party.aci])
        XCTAssertEqual(batch.messages.map(\.type), ["story", "story"])
        for member in [group.bob, group.carol] {
            XCTAssertFalse(
                try oneToOneTypes(group, to: member).contains(EnvelopeProcessor.storyType),
                "a 1:1 story envelope went to \(member.name)"
            )
        }
        let ownAci = group.alice.party.aci
        XCTAssertTrue(
            group.alice.party.server.requests(group.alice.party.putMessages(to: ownAci)).isEmpty,
            "an own-device copy was sent"
        )
    }

    /// AC1: the decrypted batch is the composer piece's story document with `groupId`, in the vectors' field order.
    func testTheDecryptedBatchIsTheStoryDocumentWithGroupIdByteForByte() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))

        try await alice(group)
            .sendGroupStory(text: Self.text, link: Self.link, groupID: group.id, groups: group.alice.groups)

        let plaintext = try await decryptLastBatch(group, as: group.carol)
        XCTAssertEqual(plaintext, expectedDocument(groupID: group.id))
        let story = try XCTUnwrap(ContentDocument.Story(
            timestamp: StoryFixture.now, text: Self.text, linkURL: Self.link, groupId: group.id
        ))
        XCTAssertEqual(plaintext, story.encoded(), "not the MSGR-23.14-IOS serializer's bytes")
    }

    /// The produced batch, delivered to Bob as the relay would (groupId-tagged, type `story`), is stored by his
    /// production `EnvelopeProcessor` as Tenants Union's story. Red against the pre-fix routing, which decrypted a
    /// `story` envelope pairwise even when group-tagged and so refused every group story.
    func testTheProducedGroupStoryIsStoredAsThatGroupsStory() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let bob = group.bob
        try await alice(group)
            .sendGroupStory(text: Self.text, link: Self.link, groupID: group.id, groups: group.alice.groups)
        let processor = StoryFixture.processor(bob.party)
        for envelope in try group.oneToOneEnvelopes(to: bob) {
            _ = try await processor.process(envelope)
        }
        try confirmGroup(group, for: bob)

        let outcome = try await processor.process(group.groupEnvelope(group.lastBatch(), to: bob))

        XCTAssertEqual(outcome, .story(nil))
        let row = try XCTUnwrap(StoryStore(database: bob.party.database).records().first)
        XCTAssertEqual(row.authorAci, group.alice.party.aci)
        XCTAssertEqual(row.content.groupId, group.id)
        XCTAssertEqual(row.content.body, "Rally at noon")
        XCTAssertEqual(row.content.linkURL, Self.link)
    }

    /// A story sent through group A's sender key that names another group is malformed: guid only, nothing stored.
    func testAGroupTaggedStoryNamingAnotherGroupIsNotStored() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let bob = group.bob
        let record = try XCTUnwrap(group.alice.groups.group(id: group.id))
        let elsewhere = try XCTUnwrap(ContentDocument.Story(
            timestamp: StoryFixture.now, text: Self.text, groupId: UUID().uuidString.lowercased()
        ))
        try await alice(group).submitGroup(
            .story(elsewhere), timestamp: StoryFixture.now, record: record, groups: group.alice.groups,
            keys: .distribute, envelopeType: EnvelopeProcessor.storyType
        )
        let processor = StoryFixture.processor(bob.party)
        for envelope in try group.oneToOneEnvelopes(to: bob) {
            _ = try await processor.process(envelope)
        }
        try confirmGroup(group, for: bob)
        let envelope = try group.groupEnvelope(group.lastBatch(), to: bob)

        let outcome = try await processor.process(envelope)

        XCTAssertEqual(outcome, .story(.malformed))
        XCTAssertTrue(try bob.party.messages.isProcessed(guid: envelope.guid))
        XCTAssertTrue(try StoryStore(database: bob.party.database).records().isEmpty)
    }

    func testAGroupThisAccountDoesNotHoldSendsNothing() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let requests = group.alice.party.server.requests.count

        do throws(MessageSendFailure) {
            try await alice(group).sendGroupStory(
                text: Self.text, groupID: UUID().uuidString.lowercased(), groups: group.alice.groups
            )
            XCTFail("a story went to a group this account does not hold")
        } catch {
            XCTAssertEqual(error, .conversationNotFound)
        }
        XCTAssertEqual(group.alice.party.server.requests.count, requests, "a request left for an unknown group")
    }

    /// The group text path keeps its `ciphertext` items after a story changed the item type for its own batch.
    func testAGroupTextAfterAStoryStillSendsCiphertextItems() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await alice(group)
            .sendGroupStory(text: Self.text, groupID: group.id, groups: group.alice.groups)

        try await group.alice.party.sender
            .sendGroupText(conversationID: conversation, body: "hello", groups: group.alice.groups)

        XCTAssertEqual(try group.lastBatch().messages.map(\.type), ["ciphertext", "ciphertext"])
        XCTAssertEqual(MessageSender.groupEnvelopeType, "ciphertext")
    }

    /// Bob's copy of the group as the server confirmed it (Alice, Bob and Carol all members), so his story gate admits
    /// Alice's group story.
    private func confirmGroup(_ group: GroupScenario, for member: GroupScenarioMember) throws {
        let current = try member.groups.group(id: group.id)
        _ = try member.groups.save(GroupRecord(
            id: group.id, key: current?.key, revision: current?.revision ?? 1, name: GroupScenario.name,
            members: [group.alice, group.bob, group.carol].map { GroupMember(aci: $0.party.aci, role: .member) }
        ))
    }
}
