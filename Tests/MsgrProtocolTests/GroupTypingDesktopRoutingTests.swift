import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.18-IOS (Jira MSGR-637): msgr-desktop sends group typing through the group send path with EVERY item tagged
/// envelope type `typing` (MSGR-22.3-DESKTOP), where iOS's own group typing goes as `ciphertext` items. Those items,
/// sender-key encrypted by the real group path and fed to Bob's PRODUCTION `EnvelopeProcessor` with the shared
/// `TypingState`, land in that group's typing entry; a `typing`-tagged item carrying anything but a typing document is
/// Unsupported (`.unsupportedEnvelopeType`, acked as poison, no message row). Red against the pre-fix
/// `decryptGroup`, which admitted only `ciphertext` and `story` and threw `.unsupportedEnvelopeType` for every
/// desktop group typing item, typing documents included.
final class GroupTypingDesktopRoutingTests: XCTestCase {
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

    /// The vectors' group (Alice, Bob, Carol), Alice's sender key already handed to Bob by a first text, and Bob's
    /// production processor feeding `typing`.
    private struct Setup {
        let group: GroupScenario
        let typing: TypingState
        let processor: EnvelopeProcessor
        let bobsGroup: String
        let direct: String
    }

    private func setup() async throws -> Setup {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory), id: TypingGroupVectors.groupID)
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await group.alice.party.sender.sendGroupText(
            conversationID: conversation,
            body: "hello",
            groups: group.alice.groups
        )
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
        return Setup(group: group, typing: typing, processor: processor, bobsGroup: bobsGroup, direct: direct)
    }

    /// Alice submits `document` through the group send path exactly as msgr-desktop does: every item envelope type
    /// `typing`. Returns the groupId-tagged envelope the relay hands Bob.
    private func desktopSend(
        _ document: ContentDocument,
        at timestamp: Int64,
        _ setup: Setup
    ) async throws -> IncomingEnvelope {
        let group = setup.group
        let record = try XCTUnwrap(group.alice.groups.group(id: group.id))
        try await group.alice.party.sender.submitGroup(
            document, timestamp: timestamp, record: record, groups: group.alice.groups,
            keys: .skip, envelopeType: TypingEnvelope.type
        )
        let batch = try group.lastBatch()
        XCTAssertEqual(batch.messages.map(\.type), ["typing", "typing"], "not the desktop's typing-tagged items")
        return try group.groupEnvelope(batch, to: group.bob)
    }

    private func typing(_ action: TypingAction, at timestamp: Int64, groupID: String) -> ContentDocument {
        .typing(action, timestamp: timestamp, groupId: groupID)
    }

    private func messageRows(_ setup: Setup) throws -> Int {
        try ProtocolFixture.rows(setup.group.bob.party.database, "SELECT count(*) FROM messages", [])
    }

    private func typingRows(_ setup: Setup) throws -> Int {
        try ProtocolFixture.rows(setup.group.bob.party.database, "SELECT count(*) FROM conversation_typing", [])
    }

    /// AC1: a desktop `started` from an active member lands in ONLY that group's typing entry, acked as a typing
    /// signal, with no message row and no stored typing row.
    func testADesktopGroupTypingStartedLandsInThatGroupsEntry() async throws {
        let setup = try await setup()
        let rows = try messageRows(setup)
        let envelope = try await desktopSend(
            typing(.started, at: Self.startedAt, groupID: setup.group.id), at: Self.startedAt, setup
        )

        let outcome = try await setup.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [setup.bobsGroup: [setup.group.alice.party.aci]], "desktop typing did not land")
        XCTAssertNil(snapshot[setup.direct], "a group typing changed the 1:1 entry")
        XCTAssertTrue(try setup.group.bob.party.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try messageRows(setup), rows, "a typing signal stored a message row")
        XCTAssertEqual(try typingRows(setup), 0)
    }

    /// AC1: a desktop `stopped` (an explicit stop, not the 15 s display expiry) clears that member's group entry.
    func testADesktopGroupTypingStoppedClearsTheEntry() async throws {
        let setup = try await setup()
        let started = try await desktopSend(
            typing(.started, at: Self.startedAt, groupID: setup.group.id), at: Self.startedAt, setup
        )
        _ = try await setup.processor.process(started)
        let stopped = try await desktopSend(
            typing(.stopped, at: Self.stoppedAt, groupID: setup.group.id), at: Self.stoppedAt, setup
        )

        let outcome = try await setup.processor.process(stopped)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:], "the desktop stop left the member typing")
    }

    /// AC2: a `typing`-tagged group item whose document is a text is Unsupported — the processor throws
    /// `.unsupportedEnvelopeType` AFTER decrypting (it is admitted now, so this is not the pre-fix admission refusal),
    /// writing no message row (no text row, no Unsupported system row) and no typing change.
    func testATypingTaggedGroupItemCarryingATextIsUnsupportedWithNoMessageRow() async throws {
        let setup = try await setup()
        let rows = try messageRows(setup)
        let text = ContentDocument.text(timestamp: Self.startedAt, body: "not a typing signal", quote: nil)
        let envelope = try await desktopSend(text, at: Self.startedAt, setup)

        do {
            _ = try await setup.processor.process(envelope)
            XCTFail("a typing-tagged group text was not Unsupported")
        } catch {
            XCTAssertEqual(error, .unsupportedEnvelopeType)
        }

        XCTAssertEqual(try messageRows(setup), rows, "a typing-tagged item landed as a message row")
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:])
    }

    /// AC2 through the production `DeliveryCoordinator`: the Unsupported item is marked processed and acked (poison),
    /// still with no message row, so a redelivery is a duplicate rather than a retry.
    func testATypingTaggedGroupItemCarryingATextIsAckedAsUnsupportedByTheCoordinator() async throws {
        let setup = try await setup()
        let rows = try messageRows(setup)
        let text = ContentDocument.text(timestamp: Self.startedAt, body: "not a typing signal", quote: nil)
        let envelope = try await desktopSend(text, at: Self.startedAt, setup)
        let bob = setup.group.bob.party
        let coordinator = DeliveryCoordinator(
            processor: setup.processor, messages: bob.messages, client: bob.server.client
        )

        let decision = await coordinator.handle(envelope)

        XCTAssertEqual(decision, .ack)
        XCTAssertTrue(try bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try messageRows(setup), rows, "an Unsupported typing-tagged item stored a row")
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:])
    }

    /// A desktop typing item whose document names ANOTHER group (sent through this group's sender key) changes no
    /// entry: `groupTyping`'s own rule still holds behind the widened admission.
    func testADesktopGroupTypingNamingAnotherGroupChangesNothing() async throws {
        let setup = try await setup()
        let elsewhere = "0f0f0f0f-0d2f-4b6a-9c7e-1f2a3b4c5d6e"
        let envelope = try await desktopSend(
            typing(.started, at: Self.startedAt, groupID: elsewhere), at: Self.startedAt, setup
        )

        _ = try await setup.processor.process(envelope)

        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:], "a typing naming another group reached an entry")
        XCTAssertEqual(try typingRows(setup), 0)
    }
}
