import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS AC1–AC3: three registered devices (Alice, Bob, Carol) on their own temp stores and stub servers. Alice
/// creates "Tenants Union" with Bob and Carol and sends "hello" with sender keys; every captured envelope is fed to the
/// recipients' real `EnvelopeProcessor`s, so what they decrypt is what the stub recorded.
final class GroupMessagingTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// AC1: one senderKeyDistribution 1:1 envelope per member device precedes the one PUT /groups/{id}/messages batch;
    /// every batch entry carries the same bytes; Bob and Carol groupDecrypt "hello".
    func testDistributionPrecedesOneIdenticalBatchThatEveryMemberDecrypts() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))

        try await group.alice.party.sender.sendGroupText(
            conversationID: conversation,
            body: "hello",
            groups: group.alice.groups
        )

        let routes = group.alice.party.server.requests.map(RouteStubURLProtocol.route(of:))
        let batchIndex = try XCTUnwrap(routes.firstIndex(of: group.putGroupMessages))
        XCTAssertEqual(
            routes.filter { $0 == group.putGroupMessages }.count,
            1,
            "the content was submitted more than once"
        )
        for member in [group.bob, group.carol] {
            let oneToOne = routes.indices.filter { routes[$0] == group.alice.party.putMessages(to: member.party.aci) }
            // The groupKey from create, then the sender-key distribution — both before the batch.
            XCTAssertEqual(oneToOne.count, 2, "expected groupKey + senderKeyDistribution to \(member.name)")
            XCTAssertTrue(
                oneToOne.allSatisfy { $0 < batchIndex },
                "a 1:1 envelope to \(member.name) came after the batch"
            )
        }

        let batch = try group.lastBatch()
        XCTAssertEqual(Set(batch.messages.map(\.destinationAci)), [group.bob.party.aci, group.carol.party.aci])
        XCTAssertEqual(batch.messages.map(\.type), ["ciphertext", "ciphertext"])
        XCTAssertEqual(Set(batch.messages.map(\.content)).count, 1, "the device entries carry different content")
        for message in batch.messages {
            XCTAssertNil(message.content.range(of: Data("hello".utf8)), "the plaintext reached the server")
        }

        for member in [group.bob, group.carol] {
            let envelopes = try group.oneToOneEnvelopes(to: member)
            XCTAssertEqual(envelopes.count, 2)
            let keyOutcome = try await member.party.processor.process(envelopes[0])
            XCTAssertEqual(keyOutcome, .applied(.groupKeyApplied(groupID: group.id)), member.name)
            let distributionOutcome = try await member.party.processor.process(envelopes[1])
            XCTAssertEqual(distributionOutcome, .applied(.senderKeyRecorded(groupID: group.id)), member.name)

            let outcome = try await member.party.processor.process(group.groupEnvelope(batch, to: member))
            guard case let .storedText(messageID, _) = outcome else { return XCTFail("\(member.name): \(outcome)") }
            XCTAssertEqual(
                try MessagingFixture.column(member.party.database, "body", messageID: messageID) as String?,
                "hello"
            )
            let stored = try XCTUnwrap(member.groups.group(id: group.id))
            XCTAssertEqual(
                try MessagingFixture.column(member.party.database, "conversation_id", messageID: messageID) as String?,
                try member.groups.conversationID(groupID: stored.id),
                "the text did not land in the group conversation"
            )
        }
    }

    /// MSGR-21.2-IOS: a group text stores its row under the composer's reserved pending identity, so the screen's
    /// pending bubble reconciles with the stored row by id (no second row, no second entrance).
    func testAGroupTextKeepsTheComposersPendingRowIdentity() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        let pendingID = UUID().uuidString.lowercased()

        let sentID = try await group.alice.party.sender.sendGroupText(
            conversationID: conversation,
            body: "hello",
            groups: group.alice.groups,
            messageID: pendingID
        )

        XCTAssertEqual(sentID, pendingID, "group storage replaced the composer's pending row identity")
        XCTAssertEqual(
            try group.alice.party.messages.snapshot(conversationID: conversation).messages.last?.id,
            pendingID
        )
    }

    /// AC2: the create call's stateCiphertext opens under the group key to the name and description, and neither the
    /// request body nor the ciphertext carries them in plaintext.
    func testTheStateCiphertextIsOpaqueToTheRelayAndOpensUnderTheGroupKey() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let request = try XCTUnwrap(group.alice.party.server.requests(GroupScenario.postGroups).first?.httpBody)
        let create = try MsgrWire.makeDecoder().decode(CreateGroupRequest.self, from: request)
        let key = try XCTUnwrap(group.alice.groups.group(id: group.id)?.key)
        XCTAssertEqual(key.count, 32)

        let state = try GroupStateCipher.open(create.stateCiphertext, key: key)
        XCTAssertEqual(state.name, GroupScenario.name)
        XCTAssertEqual(state.description, GroupScenario.description)

        for secret in [GroupScenario.name, GroupScenario.description, "Tenants", "meeting notes"] {
            XCTAssertNil(request.range(of: Data(secret.utf8)), "the create body carries '\(secret)' in plaintext")
            XCTAssertNil(create.stateCiphertext.range(of: Data(secret.utf8)), "the ciphertext carries '\(secret)'")
        }
        XCTAssertThrowsError(try GroupStateCipher.open(create.stateCiphertext, key: Data(repeating: 7, count: 32)))
        XCTAssertEqual(Set(create.members.map(\.aci)), [group.bob.party.aci, group.carol.party.aci])
    }

    /// AC3: removing Carol rotates the key to Alice's remaining member only, a fresh distribution message precedes the
    /// next send, Bob still reads it, and Carol's store cannot decrypt it.
    func testRemovingAMemberRotatesTheKeyAndTheRemovedStoreCannotDecrypt() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        let groups = group.alice.groups
        try await group.alice.party.sender.sendGroupText(conversationID: conversation, body: "hello", groups: groups)
        try await group.deliverAll(to: group.bob)
        try await group.deliverAll(to: group.carol)
        let oldKey = try XCTUnwrap(groups.group(id: group.id)?.key)
        let toCarolBefore = group.alice.party.server.requests(group.alice.party.putMessages(to: group.carol.party.aci))
        let toBobBefore = group.alice.party.server.requests(group.alice.party.putMessages(to: group.bob.party.aci))

        group.alice.party.server.on(group.patchGroup, .json(200, #"{"revision":2}"#))
        try await group.manager.update(groupID: group.id, GroupChange(removeMembers: [group.carol.party.aci]))

        let patch = try MsgrWire.makeDecoder().decode(
            GroupPatchRequest.self,
            from: XCTUnwrap(group.alice.party.server.requests(group.patchGroup).first?.httpBody)
        )
        XCTAssertEqual(patch.revision, 1)
        XCTAssertEqual(patch.members?.map(\.aci).sorted(), [group.alice.party.aci, group.bob.party.aci].sorted())
        XCTAssertNotNil(patch.stateCiphertext, "the state was not re-sealed under the new key")
        let newKey = try XCTUnwrap(groups.group(id: group.id)?.key)
        XCTAssertNotEqual(newKey, oldKey, "the key did not rotate")
        XCTAssertEqual(
            try GroupStateCipher.open(XCTUnwrap(patch.stateCiphertext), key: newKey).name,
            GroupScenario.name
        )
        XCTAssertEqual(
            try group.alice.party.party.store.senderKeyCount(distributionId: XCTUnwrap(UUID(uuidString: group.id))),
            0,
            "the removal left a sender key behind"
        )

        try await group.alice.party.sender.sendGroupText(conversationID: conversation, body: "after", groups: groups)

        // Nothing more went to Carol: neither the new key nor a distribution message.
        XCTAssertEqual(
            group.alice.party.server.requests(group.alice.party.putMessages(to: group.carol.party.aci)).count,
            toCarolBefore.count,
            "Carol received something after her removal"
        )
        // Bob got the new key, then a fresh distribution message, both before the second batch.
        let routes = group.alice.party.server.requests.map(RouteStubURLProtocol.route(of:))
        let secondBatch = try XCTUnwrap(routes.lastIndex(of: group.putGroupMessages))
        let toBob = routes.indices.filter { routes[$0] == group.alice.party.putMessages(to: group.bob.party.aci) }
        XCTAssertEqual(toBob.count, toBobBefore.count + 2)
        XCTAssertTrue(toBob.allSatisfy { $0 < secondBatch })

        try await assertOnlyBobReadsTheNextMessage(group, newKey: newKey)
    }

    /// AC3's second half: Bob takes the new key and the fresh distribution message and reads "after"; Carol, who still
    /// holds Alice's old sender key, cannot decrypt it.
    private func assertOnlyBobReadsTheNextMessage(_ group: GroupScenario, newKey: Data) async throws {
        let bobEnvelopes = try group.oneToOneEnvelopes(to: group.bob).suffix(2)
        let keyOutcome = try await group.bob.party.processor.process(XCTUnwrap(bobEnvelopes.first))
        XCTAssertEqual(keyOutcome, .applied(.groupKeyApplied(groupID: group.id)))
        XCTAssertEqual(try group.bob.groups.group(id: group.id)?.key, newKey, "Bob does not hold the new key")
        let distribution = try await group.bob.party.processor.process(XCTUnwrap(bobEnvelopes.last))
        XCTAssertEqual(distribution, .applied(.senderKeyRecorded(groupID: group.id)))

        let batch = try group.lastBatch()
        XCTAssertEqual(batch.messages.map(\.destinationAci), [group.bob.party.aci], "the batch still addresses Carol")
        guard case let .storedText(bobID, _) = try await group.bob.party.processor.process(
            group.groupEnvelope(batch, to: group.bob)
        ) else { return XCTFail("Bob could not read the message after the rotation") }
        XCTAssertEqual(
            try MessagingFixture.column(group.bob.party.database, "body", messageID: bobID) as String?,
            "after"
        )

        // Carol still holds Alice's OLD sender key; the new chain must not open with it.
        let alice = try ProtocolAddress(name: group.alice.party.aci, deviceId: 1)
        let content = try XCTUnwrap(batch.messages.first?.content)
        XCTAssertThrowsError(
            try groupDecrypt(content, from: alice, store: group.carol.party.party.store, context: NullContext()),
            "Carol's store decrypted a message sent after her removal"
        )
    }
}

/// One member device of the scenario.
struct GroupScenarioMember {
    let name: String
    let party: MessagingParty
    let groups: GroupStore
}

/// Alice created the group with Bob and Carol: their bundles are served, the create and batch routes answer, and the
/// group key went to both.
struct GroupScenario {
    static let name = "Tenants Union"
    static let description = "Building updates and meeting notes"
    static let postGroups = "POST /v1/groups"

    let id: String
    let alice: GroupScenarioMember
    let bob: GroupScenarioMember
    let carol: GroupScenarioMember
    let manager: GroupManager

    var putGroupMessages: String {
        "PUT /v1/groups/\(id)/messages"
    }

    var patchGroup: String {
        "PATCH /v1/groups/\(id)"
    }

    /// `id` is the server's group id (MSGR-22.2-IOS pins it to the typing vectors' group).
    static func make(in root: URL, id: String = UUID().uuidString.lowercased()) async throws -> GroupScenario {
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let carol = try MessagingFixture.party("carol", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        try await MessagingFixture.connect(alice, to: carol, upload: MessagingFixture.publish(carol))
        alice.server.on(postGroups, .json(200, #"{"id":"\#(id)","revision":1}"#))
        alice.server.on("PUT /v1/groups/\(id)/messages", .json(200, "{}"))
        let groups = GroupStore(database: alice.database)
        let manager = GroupManager(groups: groups, sender: alice.sender, client: alice.server.client)
        try await manager.create(name: name, description: description, members: [bob.aci, carol.aci])
        return GroupScenario(
            id: id,
            alice: GroupScenarioMember(name: "Alice", party: alice, groups: groups),
            bob: GroupScenarioMember(name: "Bob", party: bob, groups: GroupStore(database: bob.database)),
            carol: GroupScenarioMember(name: "Carol", party: carol, groups: GroupStore(database: carol.database)),
            manager: manager
        )
    }

    /// The last group batch Alice submitted.
    func lastBatch() throws -> GroupMessageBatch {
        try MsgrWire.makeDecoder().decode(
            GroupMessageBatch.self,
            from: XCTUnwrap(alice.party.server.requests(putGroupMessages).last?.httpBody)
        )
    }

    /// Every 1:1 envelope Alice submitted to `member`, in order.
    func oneToOneEnvelopes(to member: GroupScenarioMember) throws -> [IncomingEnvelope] {
        try alice.party.batches(to: member.party.aci).map { batch in
            try MessagingFixture.envelope(batch, from: alice.party, toDevice: member.party.deviceId)
        }
    }

    /// The envelope the server would deliver to `member` for a group batch: tagged with the group id.
    func groupEnvelope(_ batch: GroupMessageBatch, to member: GroupScenarioMember) throws -> IncomingEnvelope {
        let message = try XCTUnwrap(batch.messages.first { $0.destinationAci == member.party.aci })
        return IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: message.type,
            sourceAci: alice.party.aci,
            sourceDeviceId: alice.party.deviceId,
            timestamp: batch.timestamp,
            content: message.content,
            groupId: id
        )
    }

    /// Processes every 1:1 envelope and the last group batch for `member`.
    func deliverAll(to member: GroupScenarioMember) async throws {
        for envelope in try oneToOneEnvelopes(to: member) {
            _ = try await member.party.processor.process(envelope)
        }
        _ = try await member.party.processor.process(groupEnvelope(lastBatch(), to: member))
    }
}
