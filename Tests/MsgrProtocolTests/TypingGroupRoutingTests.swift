import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-22.4-IOS AC7: the group typing vectors of docs/content-schema.md, encrypted through a real two-identity
/// LibSignalClient session and fed through the PRODUCTION `EnvelopeProcessor`, land in that group's typing entry; the
/// same document without `groupId` lands in the sender's 1:1 entry; a `groupId` document never changes a 1:1 entry;
/// an unknown group (or a sender off the active roster) changes nothing; a landed message clears its sender's entry.
/// Red against the pre-22.4 decoder, which dropped `groupId` and filed the group vector under the 1:1 conversation.
final class TypingGroupRoutingTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice sending to Bob; Bob holding an accepted 1:1 with Alice and the vectors' group with Alice on its roster,
    /// and a production processor feeding `typing`.
    private struct Setup {
        let alice: MessagingParty
        let bob: MessagingParty
        let direct: String
        let group: String
        let typing: TypingState
        let processor: EnvelopeProcessor
    }

    private func setup(aliceRole: GroupRole = .member) async throws -> Setup {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let direct = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        let group = try GroupStore(database: bob.database).save(
            GroupRecord(
                id: TypingGroupVectors.groupID,
                key: Data(repeating: 9, count: 32),
                revision: 1,
                name: "Tenants Union",
                members: [GroupMember(aci: bob.aci, role: .admin), GroupMember(aci: alice.aci, role: aliceRole)]
            )
        )
        let typing = TypingState()
        let processor = EnvelopeProcessor(
            store: bob.party.store,
            messages: bob.messages,
            sender: bob.sender,
            localAci: bob.aci,
            localDeviceId: bob.deviceId,
            typing: typing
        )
        return Setup(alice: alice, bob: bob, direct: direct, group: group, typing: typing, processor: processor)
    }

    /// Alice submits exactly `bytes` to Bob in envelope type `typing`; Bob's production processor applies it.
    @discardableResult
    private func deliver(_ bytes: Data, _ setup: Setup) async throws -> EnvelopeOutcome {
        try await setup.alice.sender.submit(
            encoded: bytes,
            timestamp: Int64(Date().timeIntervalSince1970 * 1000),
            to: setup.bob.aci,
            envelopeType: TypingEnvelope.type
        )
        return try await setup.processor.process(MessagingFixture.lastEnvelope(from: setup.alice, to: setup.bob))
    }

    private func typingRows(_ setup: Setup) throws -> Int {
        try ProtocolFixture.rows(setup.bob.database, "SELECT count(*) FROM conversation_typing", [])
    }

    private func oneToOne(_ action: TypingAction) -> Data {
        ContentDocument.typing(action, timestamp: 1_700_000_000_000).encoded()
    }

    func testTheGroupVectorLandsInThatGroupsEntryAndNeverInTheOneToOne() async throws {
        let setup = try await setup()

        let outcome = try await deliver(TypingGroupVectors.started(), setup)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [setup.group: [setup.alice.aci]], "the group vector did not land in the group's entry")
        XCTAssertNil(snapshot[setup.direct], "a groupId document changed the 1:1 entry")
        XCTAssertEqual(try typingRows(setup), 0, "a groupId document set the 1:1 conversation's typing row")
    }

    func testTheSameDocumentWithoutGroupIdLandsInTheSendersOneToOneEntry() async throws {
        let setup = try await setup()

        let outcome = try await deliver(oneToOne(.started), setup)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [setup.direct: [setup.alice.aci]])
        XCTAssertEqual(
            try typingRows(setup),
            0,
            "with the shared state installed a stored typing row is a second typing state the screens could disagree on"
        )
    }

    /// A processor without the shared state (the Notification Service Extension, a second process) keeps writing the
    /// stored row, as before MSGR-22.4-IOS.
    func testWithoutTheSharedStateTheOneToOneStoredRowIsStillWritten() async throws {
        let setup = try await setup()
        let processor = EnvelopeProcessor(
            store: setup.bob.party.store,
            messages: setup.bob.messages,
            sender: setup.bob.sender,
            localAci: setup.bob.aci,
            localDeviceId: setup.bob.deviceId
        )
        try await setup.alice.sender.submit(
            encoded: oneToOne(.started),
            timestamp: Int64(Date().timeIntervalSince1970 * 1000),
            to: setup.bob.aci,
            envelopeType: TypingEnvelope.type
        )

        let outcome = try await processor.process(MessagingFixture.lastEnvelope(from: setup.alice, to: setup.bob))

        XCTAssertEqual(outcome, .applied(.typingApplied))
        XCTAssertEqual(try typingRows(setup), 1)
    }

    func testAGroupStoppedNeverClearsTheOneToOneEntry() async throws {
        let setup = try await setup()
        try await deliver(oneToOne(.started), setup)
        try await deliver(TypingGroupVectors.started(), setup)

        try await deliver(TypingGroupVectors.stopped(), setup)

        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [setup.direct: [setup.alice.aci]], "the group stop cleared the wrong entry")
    }

    func testAnUnknownGroupIdChangesNoEntry() async throws {
        let setup = try await setup()
        let unknown = Data(
            (#"{"v":1,"kind":"typing","action":"started","timestamp":1700000000000,"#
                + #""groupId":"0f0f0f0f-0d2f-4b6a-9c7e-1f2a3b4c5d6e"}"#).utf8
        )

        let outcome = try await deliver(unknown, setup)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:], "a typing for an unknown group changed an entry")
        XCTAssertEqual(try typingRows(setup), 0)
    }

    func testASenderOffTheActiveRosterChangesNoEntry() async throws {
        let setup = try await setup(aliceRole: .pending)

        try await deliver(TypingGroupVectors.started(), setup)

        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:], "a pending member's typing reached the group's entry")
    }

    func testAMalformedGroupIdIsNeverReadAsAOneToOneSignal() async throws {
        let setup = try await setup()
        let malformed = Data(
            #"{"v":1,"kind":"typing","action":"started","timestamp":1700000000000,"groupId":"not-a-group"}"#.utf8
        )

        try await deliver(malformed, setup)

        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:])
        XCTAssertEqual(try typingRows(setup), 0)
    }

    func testATextFromTheTyperClearsItsOneToOneEntry() async throws {
        let setup = try await setup()
        try await deliver(oneToOne(.started), setup)
        let alicesChat = try setup.alice.conversations.openOrCreateDirectConversation(aci: setup.bob.aci)

        try await setup.alice.sender.sendText(conversationID: alicesChat, body: "Call me when you're free")
        let outcome = try await setup.processor.process(MessagingFixture.lastEnvelope(from: setup.alice, to: setup.bob))

        guard case .storedText = outcome else { return XCTFail("unexpected \(outcome)") }
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:], "the landed message left its sender typing")
    }

    func testAnUndecryptableTypingEnvelopeChangesNoEntry() async throws {
        let setup = try await setup()
        let garbage = IncomingEnvelope(
            guid: "g-typing-poison",
            type: TypingEnvelope.type,
            sourceAci: setup.alice.aci,
            sourceDeviceId: setup.alice.deviceId,
            timestamp: 4242,
            content: Data(repeating: 7, count: 64)
        )

        let outcome = try await setup.processor.process(garbage)

        XCTAssertEqual(outcome, .applied(.ignored))
        let snapshot = await setup.typing.snapshot()
        XCTAssertEqual(snapshot, [:])
    }
}

/// The two group typing vectors of docs/content-schema.md (MSGR-22.4-IOS), read from the doc itself.
enum TypingGroupVectors {
    static let groupID = "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"

    struct Vector {
        let name: String
        let bytes: Int
        let padded: Int
        let json: Data
    }

    static func all(in file: URL = docURL) throws -> [Vector] {
        let text = try String(contentsOf: file, encoding: .utf8)
        let pattern = try NSRegularExpression(
            pattern: #"```json vector=(typing-(?:started|stopped)-group) bytes=(\d+) padded=(\d+)\n(.+)\n```"#
        )
        let range = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: range).compactMap { match in
            guard let name = Range(match.range(at: 1), in: text),
                  let bytes = Range(match.range(at: 2), in: text).flatMap({ Int(text[$0]) }),
                  let padded = Range(match.range(at: 3), in: text).flatMap({ Int(text[$0]) }),
                  let json = Range(match.range(at: 4), in: text)
            else { return nil }
            return Vector(name: String(text[name]), bytes: bytes, padded: padded, json: Data(text[json].utf8))
        }
    }

    static func started() throws -> Data {
        try XCTUnwrap(all().first { $0.name == "typing-started-group" }).json
    }

    static func stopped() throws -> Data {
        try XCTUnwrap(all().first { $0.name == "typing-stopped-group" }).json
    }

    /// This repo's root.
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let docURL = repoRoot.appendingPathComponent("docs/content-schema.md")

    /// Every group typing document spelled out in `file`, in order, once each: any single-line JSON object naming
    /// `"kind":"typing"` and carrying `groupId`, whatever fence or table the doc puts it in — so a counterpart whose
    /// doc lays its vectors out differently is still compared on the bytes themselves.
    static func groupTypingDocuments(in file: URL) throws -> [String] {
        let text = try String(contentsOf: file, encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"\{[^{}\n]*"kind":"typing"[^{}\n]*\}"#)
        let range = NSRange(text.startIndex..., in: text)
        var seen: [String] = []
        for match in pattern.matches(in: text, range: range) {
            guard let span = Range(match.range, in: text) else { continue }
            let document = String(text[span])
            if document.contains(#""groupId""#), !seen.contains(document) {
                seen.append(document)
            }
        }
        return seen
    }

    /// The two vectors' JSON as text, for comparing with another doc's documents.
    static func vectorTexts() throws -> [String] {
        try all().map { try XCTUnwrap(String(bytes: $0.json, encoding: .utf8), $0.name) }
    }

    /// `repo`'s docs/content-schema.md in a checkout beside this repo or beside any of its ancestors, or nil (a ticket
    /// worktree sits in `repos/.worktrees/<name>`, its sibling checkouts in `repos/`).
    static func siblingDoc(repo: String) -> URL? {
        var directory = repoRoot.deletingLastPathComponent()
        while directory.path != "/" {
            let candidate = directory.appendingPathComponent(repo).appendingPathComponent("docs/content-schema.md")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }
}
