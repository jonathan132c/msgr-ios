import Foundation
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-5.5-IOS x MSGR-5.3-IOS: an attachment sent in a chat with a disappearing-message timer carries the timer in
/// its content document (absent without one, so the pinned bytes stay), expires `timer` after send on the sender and
/// counts down from the read on the receiver.
final class AttachmentTimerTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let id = "0f8e2a64-5b3c-4d1e-9a7f-2c6b8d4e1a35"

    /// A canonical one-file attachment document; `timer` is the raw `"expireTimerSeconds":<n>,` member, if any.
    private static func document(timer: String = "") -> String {
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        let nonce = Data(repeating: 2, count: 12).base64EncodedString()
        let digest = Data(repeating: 3, count: 32).base64EncodedString()
        let file = #"{"attachmentId":"\#(id)","contentType":"image/jpeg","digest":"\#(digest)","key":"\#(key)","#
            + #""nonce":"\#(nonce)","size":1,"viewOnce":false}"#
        return #"{"attachments":[\#(file)],\#(timer)"kind":"attachment","timestamp":9,"v":1}"#
    }

    func testTheTimerRoundTripsAndIsAbsentWithoutOne() {
        let timed = Self.document(timer: #""expireTimerSeconds":30,"#)
        let decoded = ContentDocument.decode(Data(timed.utf8))
        guard case let .attachment(timestamp, body, files, timer, _) = decoded else {
            return XCTFail("did not decode as an attachment: \(decoded)")
        }
        XCTAssertEqual(timestamp, 9)
        XCTAssertNil(body)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(timer, 30)
        XCTAssertEqual(String(bytes: decoded.encoded(), encoding: .utf8), timed, "canonical bytes round trip")

        let untimed = Self.document()
        let plain = ContentDocument.decode(Data(untimed.utf8))
        guard case let .attachment(_, _, _, none, _) = plain else { return XCTFail("did not decode: \(plain)") }
        XCTAssertNil(none)
        XCTAssertEqual(String(bytes: plain.encoded(), encoding: .utf8), untimed, "no timer, no key: bytes unchanged")

        let negative = Self.document(timer: #""expireTimerSeconds":-1,"#)
        XCTAssertEqual(ContentDocument.decode(Data(negative.utf8)), .unsupported(timestamp: 9), "a negative timer")
    }

    /// End to end over two real parties: Alice's copy expires 30 s after its timestamp; Bob's carries the timer from
    /// the decrypted document with no expiry until he reads it, then expires 30 s after the read.
    func testATimedAttachmentExpiresFromSendAndFromRead() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let payload = Data("a small pdf".utf8)
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            alice,
            id: id,
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(payload.count))
        )
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        try alice.messages.setLocalTimer(conversationID: conversation, seconds: 30, timestamp: 1)

        let sentID = try await AttachmentFixture.sender(for: alice, root: root).sendAttachment(
            conversationID: conversation,
            source: OutgoingAttachmentSource(
                content: .data(payload),
                contentType: "application/pdf",
                fileName: "notes.pdf",
                durationMs: nil,
                viewOnce: false
            )
        )

        let sentAt = try XCTUnwrap(MessagingFixture.column(alice.database, "timestamp", messageID: sentID) as Int64?)
        XCTAssertEqual(
            try MessagingFixture.column(alice.database, "expires_at", messageID: sentID) as Int64?,
            sentAt + 30000,
            "the sender's copy expires 30 s after send"
        )

        guard case let .storedAttachment(bobID, _) = try await bob.processor.process(
            MessagingFixture.lastEnvelope(from: alice, to: bob)
        ) else { return XCTFail("not stored") }
        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "expire_timer_seconds", messageID: bobID) as Int?,
            30,
            "the decrypted document carried the sender's timer"
        )
        XCTAssertNil(try MessagingFixture.column(bob.database, "expires_at", messageID: bobID) as Int64?, "until read")

        let bobConversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        try bob.messages.markRead(conversationID: bobConversation, messageIDs: [bobID], readAt: 5000)

        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "expires_at", messageID: bobID) as Int64?,
            35000,
            "read at 5 s, +30 s"
        )
    }
}
