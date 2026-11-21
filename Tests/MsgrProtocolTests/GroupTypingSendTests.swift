import Foundation
import LibSignalClient
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-22.2-IOS: the group typing SENDER over the real group send path. Alice (the scenario's sender) holds the
/// vectors' group with Bob and Carol and has sent one text (so her sender key is distributed); her typing documents go
/// through `sendGroupTyping` → `submitGroup` → `PUT /groups/{id}/messages`, and what a member decrypts is compared
/// byte for byte with docs/content-schema.md's vectors (AC1) and fed to the PRODUCTION `EnvelopeProcessor` (AC3).
final class GroupTypingSendTests: XCTestCase {
    private static let startedAt: Int64 = 1_700_000_000_000
    private static let stoppedAt: Int64 = 1_700_000_002_000

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The vectors' group, with Alice's sender key already handed out by a first text.
    private func scenario() async throws -> (GroupScenario, conversation: String) {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory), id: TypingGroupVectors.groupID)
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await group.alice.party.sender.sendGroupText(
            conversationID: conversation,
            body: "hello",
            groups: group.alice.groups
        )
        return (group, conversation)
    }

    /// Alice's sender over her own stores, its clock pinned to `milliseconds`, so the document's (and the batch's)
    /// timestamp is exactly the vector's.
    private func alice(
        _ group: GroupScenario,
        at milliseconds: Int64,
        typingIndicators: Bool = true
    ) -> MessageSender {
        var preferences = PrivacyPreferences.defaults
        preferences.typingIndicators = typingIndicators
        let pinned = preferences
        return MessageSender(
            store: group.alice.party.party.store,
            messages: group.alice.party.messages,
            client: group.alice.party.server.client,
            clock: PreKeyClock { Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000) },
            preferences: { pinned }
        )
    }

    /// What `member` decrypts from the last group batch, padding included (its 1:1 envelopes processed first).
    private func decryptLastBatch(_ group: GroupScenario, as member: GroupScenarioMember) async throws -> Data {
        for envelope in try group.oneToOneEnvelopes(to: member) {
            _ = try await member.party.processor.process(envelope)
        }
        let batch = try group.lastBatch()
        let content = try XCTUnwrap(batch.messages.first { $0.destinationAci == member.party.aci }?.content)
        return try Data(groupDecrypt(
            content,
            from: ProtocolAddress(name: group.alice.party.aci, deviceId: UInt32(group.alice.party.deviceId)),
            store: member.party.party.store,
            context: NullContext()
        ))
    }

    private func groupBatches(_ group: GroupScenario) -> Int {
        group.alice.party.server.requests(group.putGroupMessages).count
    }

    /// AC1: one started document, produced through the group send path, is the doc's vector byte for byte.
    func testAStartedTravelsThroughTheGroupPathAsTheDocVectorByteForByte() async throws {
        let (group, conversation) = try await scenario()
        let batchesBefore = groupBatches(group)

        let sent = try await alice(group, at: Self.startedAt)
            .sendGroupTyping(.started, conversationID: conversation, groups: group.alice.groups)

        XCTAssertTrue(sent)
        XCTAssertEqual(groupBatches(group), batchesBefore + 1, "the started did not go as ONE group batch")
        let batch = try group.lastBatch()
        XCTAssertEqual(batch.timestamp, Self.startedAt)
        XCTAssertEqual(Set(batch.messages.map(\.destinationAci)), [group.bob.party.aci, group.carol.party.aci])
        XCTAssertEqual(batch.messages.map(\.type), ["ciphertext", "ciphertext"])
        let plaintext = try await decryptLastBatch(group, as: group.carol)
        XCTAssertEqual(plaintext.count, 160, "the 117-byte vector pads to one 160-byte block")
        XCTAssertEqual(ContentPadding.unpad(plaintext), try TypingGroupVectors.started())
    }

    /// AC1 / AC2: the stopped carries the group's groupId through the same path, the stopped vector byte for byte.
    func testAStoppedTravelsThroughTheGroupPathAsTheDocVectorByteForByte() async throws {
        let (group, conversation) = try await scenario()

        try await alice(group, at: Self.stoppedAt)
            .sendGroupTyping(.stopped, conversationID: conversation, groups: group.alice.groups)

        XCTAssertEqual(try group.lastBatch().timestamp, Self.stoppedAt)
        let plaintext = try await decryptLastBatch(group, as: group.carol)
        XCTAssertEqual(ContentPadding.unpad(plaintext), try TypingGroupVectors.stopped())
    }

    func testATypingStoresNoRow() async throws {
        let (group, conversation) = try await scenario()
        let rows = try group.alice.party.messages.snapshot(conversationID: conversation).messages.count

        try await alice(group, at: Self.startedAt)
            .sendGroupTyping(.started, conversationID: conversation, groups: group.alice.groups)

        XCTAssertEqual(
            try group.alice.party.messages.snapshot(conversationID: conversation).messages.count,
            rows,
            "a typing signal stored a message row"
        )
    }

    func testTypingIndicatorsOffSendsNothing() async throws {
        let (group, conversation) = try await scenario()
        let requests = group.alice.party.server.requests.count

        let sent = try await alice(group, at: Self.startedAt, typingIndicators: false)
            .sendGroupTyping(.started, conversationID: conversation, groups: group.alice.groups)

        XCTAssertFalse(sent)
        XCTAssertEqual(group.alice.party.server.requests.count, requests, "a request left with Typing indicators off")
    }

    /// The roster is not refreshed per signal, so a sender key that still has to be handed out (no text sent yet) is
    /// never handed out by a typing: it fails before any request.
    func testATypingNeverDistributesASenderKey() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory), id: TypingGroupVectors.groupID)
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        let requests = group.alice.party.server.requests.count

        let sender = alice(group, at: Self.startedAt)
        do throws(MessageSendFailure) {
            try await sender
                .sendGroupTyping(.started, conversationID: conversation, groups: group.alice.groups)
            XCTFail("a typing before the first text was sent")
        } catch {
            XCTAssertEqual(error, .network)
        }
        XCTAssertEqual(group.alice.party.server.requests.count, requests, "a typing reached the relay")
    }

    /// MSGR-11.167-IOS: a typing hands out no key. Bob is still owed the group key (an earlier fan-out missed him);
    /// a typing goes as ONE group batch with no 1:1 send to anyone and leaves him owed, and the next TEXT still
    /// redelivers it ahead of its batch.
    func testATypingNeverRedeliversAnOwedGroupKeyButTheNextTextDoes() async throws {
        let (group, conversation) = try await scenario()
        let alice = group.alice.party
        try group.alice.groups.addPendingKeyRecipients(groupID: group.id, [group.bob.party.aci])
        let toBob = alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count
        let toCarol = alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count
        let batchesBefore = groupBatches(group)

        let sent = try await self.alice(group, at: Self.startedAt)
            .sendGroupTyping(.started, conversationID: conversation, groups: group.alice.groups)

        XCTAssertTrue(sent)
        XCTAssertEqual(groupBatches(group), batchesBefore + 1, "the started did not go as ONE group batch")
        XCTAssertEqual(
            alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count,
            toBob,
            "a typing redelivered the owed group key 1:1"
        )
        XCTAssertEqual(alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count, toCarol)
        XCTAssertEqual(try group.alice.groups.pendingKeyRecipients(groupID: group.id), [group.bob.party.aci])

        try await alice.sender.sendGroupText(conversationID: conversation, body: "again", groups: group.alice.groups)

        XCTAssertEqual(alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count, toBob + 1)
        XCTAssertEqual(try group.alice.groups.pendingKeyRecipients(groupID: group.id), [])
    }

    /// AC3: the started the group SENDER produced, delivered to Bob as the relay would (group-tagged) and applied by
    /// his production `EnvelopeProcessor` with the shared typing state, adds Alice to that group's entry and nowhere
    /// else — no 1:1 entry changes and no row is stored.
    func testTheProducedStartedLoopsBackIntoOnlyThatGroupsTypingEntry() async throws {
        let (group, conversation) = try await scenario()
        let bob = group.bob
        let typing = TypingState()
        let processor = EnvelopeProcessor(
            store: bob.party.party.store,
            messages: bob.party.messages,
            sender: bob.party.sender,
            localAci: bob.party.aci,
            localDeviceId: bob.party.deviceId,
            typing: typing
        )
        let direct = try bob.party.conversations.openOrCreateDirectConversation(aci: group.alice.party.aci)
        for envelope in try group.oneToOneEnvelopes(to: bob) {
            _ = try await processor.process(envelope)
        }
        _ = try await processor.process(group.groupEnvelope(group.lastBatch(), to: bob))
        let bobsGroup = try XCTUnwrap(bob.groups.conversationID(groupID: group.id))
        let rows = try bob.party.messages.snapshot(conversationID: bobsGroup).messages.count
        let before = await typing.snapshot()
        XCTAssertNil(before[direct])

        try await alice(group, at: Self.startedAt)
            .sendGroupTyping(.started, conversationID: conversation, groups: group.alice.groups)
        let outcome = try await processor.process(group.groupEnvelope(group.lastBatch(), to: bob))

        XCTAssertEqual(outcome, .applied(.typingApplied))
        let snapshot = await typing.snapshot()
        XCTAssertEqual(snapshot, [bobsGroup: [group.alice.party.aci]], "the started did not land in only the group")
        XCTAssertNil(snapshot[direct], "a group typing changed the 1:1 entry")
        XCTAssertEqual(try bob.party.messages.snapshot(conversationID: bobsGroup).messages.count, rows)
    }
}
