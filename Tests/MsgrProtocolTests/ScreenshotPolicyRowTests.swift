import Foundation
import GRDB
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.17-IOS AC1 through the production `EnvelopeProcessor` over two real parties: the system row a received
/// `screenshotPolicy` adds — only when it CHANGES the stored peer requirement, naming the chat's title (or "Unknown",
/// never the aci), carrying the envelope's guid and sender, and never typed (so nothing announces it).
final class ScreenshotPolicyRowTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Pair {
        let alice: MessagingParty
        let bob: MessagingParty
        let conversation: String
    }

    private func pair(title: String? = "Mara") async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let conversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        try retitle(bob, conversation, title)
        return Pair(alice: alice, bob: bob, conversation: conversation)
    }

    /// Synchronous, so GRDB's blocking read / write is chosen inside the async tests.
    private func retitle(_ bob: MessagingParty, _ conversation: String, _ title: String?) throws {
        try bob.database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = ? WHERE id = ?", arguments: [title, conversation])
        }
    }

    private func rowFields(_ pair: Pair) throws -> [String?]? {
        try pair.bob.database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT sender_aci, guid, system_type FROM messages")
                .map { [$0["sender_aci"], $0["guid"], $0["system_type"]] }
        }
    }

    private func peerStamp(_ pair: Pair) throws -> Int64? {
        try pair.bob.database.queue.read { db in
            try Int64.fetchOne(db, sql: "SELECT peer_screenshot_requirement_at FROM conversations")
        }
    }

    private func deliver(_ document: ContentDocument, _ pair: Pair, guid: String = UUID().uuidString) async throws {
        try await pair.alice.sender.submit(document, timestamp: pair.alice.sender.nextTimestamp(), to: pair.bob.aci)
        let batch = try XCTUnwrap(pair.alice.batches(to: pair.bob.aci).last)
        _ = try await pair.bob.processor.process(MessagingFixture.envelope(batch, from: pair.alice, guid: guid))
    }

    private func policy(_ on: Bool, at timestamp: Int64) -> ContentDocument {
        .screenshotPolicy(blockScreenshotters: on, timestamp: timestamp)
    }

    private func bodies(_ pair: Pair) throws -> [String?] {
        try pair.bob.messages.snapshot(conversationID: pair.conversation).messages.map(\.body)
    }

    func testTheRowCarriesTheEnvelopesGuidAndSenderAndNoSystemType() async throws {
        let pair = try await pair()

        try await deliver(policy(true, at: 100), pair, guid: "policy-1")

        XCTAssertEqual(try rowFields(pair), [pair.alice.aci, "policy-1", nil])
    }

    func testABlankTitleNamesUnknownNeverTheAci() async throws {
        let pair = try await pair(title: "   ")

        try await deliver(policy(true, at: 100), pair)

        XCTAssertEqual(try bodies(pair), ["Unknown requires screenshot blocking"])
    }

    func testAWithdrawalAddsTheStoppedRequiringRow() async throws {
        let pair = try await pair()
        try await deliver(policy(true, at: 100), pair)

        try await deliver(policy(false, at: 200), pair)

        XCTAssertEqual(
            try bodies(pair),
            ["Mara requires screenshot blocking", "Mara stopped requiring screenshot blocking"]
        )
    }

    /// A first-ever `false` and a newer document with the same boolean move only the stamp: no row.
    func testAnUnchangedPolicyAddsNoRowButMovesTheStamp() async throws {
        let pair = try await pair()
        try await deliver(policy(false, at: 50), pair)
        XCTAssertEqual(try bodies(pair), [], "a first false is not a change")
        try await deliver(policy(true, at: 100), pair)

        try await deliver(policy(true, at: 200), pair)

        XCTAssertEqual(try bodies(pair), ["Mara requires screenshot blocking"])
        XCTAssertEqual(try peerStamp(pair), 200)
    }

    /// A text that re-teaches the requirement raises it without writing the policy row.
    func testATextRelearningTheRequirementWritesNoPolicyRow() async throws {
        let pair = try await pair()

        try await deliver(.text(timestamp: 700, body: "hello", quote: nil, blockScreenshotters: true), pair)

        XCTAssertEqual(try bodies(pair), ["hello"])
        XCTAssertTrue(try pair.bob.messages.peerScreenshotRequirement(conversationID: pair.conversation))
    }
}
