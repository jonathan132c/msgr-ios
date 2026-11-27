import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-23.14-IOS over real parties (LibSignalClient sessions, encrypted stores, stub relays, one injected clock): Rose
/// posts a text story to My story. Exactly her accepted direct peers' devices get one `story` envelope each, whose
/// plaintext is the canonical story document (the `story-text` vector's fixed field order); blocked, pending, group
/// and Note to Self get nothing; a 409 device mismatch is retried as for messages and a relay failure is thrown.
final class MessageSenderStoryPostTests: XCTestCase {
    private var directory: URL?
    private let clock = TestClock(Date(timeIntervalSince1970: 1_767_312_000))
    private static let body = "Moving day is Sunday. Pizza for anyone with a dolly."

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Rose, three accepted peers she can reach, and the acis of a blocked and a pending conversation.
    private struct Audience {
        let rose: MessagingParty
        let accepted: [MessagingParty]
        let blocked: String
        let pending: String
    }

    private func audience() async throws -> Audience {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root, clock: clock.clock)
        var accepted: [MessagingParty] = []
        for name in ["mara", "jonas", "dad"] {
            let peer = try MessagingFixture.party(name, in: root, clock: clock.clock)
            try await MessagingFixture.connect(rose, to: peer, upload: MessagingFixture.publish(peer))
            _ = try rose.conversations.openOrCreateDirectConversation(aci: peer.aci)
            _ = try peer.conversations.openOrCreateDirectConversation(aci: rose.aci)
            peer.server.on(peer.putMessages(to: rose.aci), ProtocolFixture.accepted)
            accepted.append(peer)
        }
        let blocked = UUID().uuidString.lowercased()
        let blockedID = try rose.conversations.openOrCreateDirectConversation(aci: blocked)
        try rose.conversations.setBlocked(true, conversationID: blockedID)
        let pending = UUID().uuidString.lowercased()
        try rose.conversations.insertConversation(NewConversation(
            id: "pending", kind: .direct, title: "A Stranger", recipientAci: pending, isMessageRequest: true
        ))
        try rose.conversations.insertConversation(NewConversation(
            id: "group", kind: .group, title: "Tenants Union", recipientAci: UUID().uuidString.lowercased()
        ))
        try rose.conversations.ensureNoteToSelf()
        return Audience(rose: rose, accepted: accepted, blocked: blocked, pending: pending)
    }

    private static func expected(timestamp: Int64, background: String, font: String = "display") -> String {
        #"{"v":1,"kind":"story","timestamp":\#(timestamp),"text":{"body":"\#(body)","background":"\#(background)","#
            + #""font":"\#(font)"}}"#
    }

    /// `recipient`'s plaintext of Rose's last batch to it, decrypted by hand so the exact bytes can be compared.
    private func plaintext(from rose: MessagingParty, to recipient: MessagingParty) throws -> String {
        let envelope = try MessagingFixture.lastEnvelope(from: rose, to: recipient)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: recipient.aci, deviceId: UInt32(recipient.deviceId)),
            sessionStore: recipient.party.store,
            identityStore: recipient.party.store,
            preKeyStore: recipient.party.store,
            signedPreKeyStore: recipient.party.store,
            kyberPreKeyStore: recipient.party.store,
            context: NullContext()
        )
        return try XCTUnwrap(String(bytes: ContentPadding.unpad(padded), encoding: .utf8))
    }

    private func puts(_ party: MessagingParty) -> [String] {
        party.server.requests.map(RouteStubURLProtocol.route(of:)).filter { $0.hasPrefix("PUT ") }
    }

    // MARK: - AC1

    func testAPostFansOutToExactlyTheAcceptedPeersAsStoryEnvelopesWithTheCanonicalDocument() async throws {
        let audience = try await audience()
        let rose = audience.rose

        let timestamp = try await rose.sender.sendStory(
            text: ContentDocument.StoryText(body: Self.body, background: "#3E6B14", font: "display")
        )

        XCTAssertEqual(
            Set(puts(rose)), Set(audience.accepted.map { rose.putMessages(to: $0.aci) }),
            "exactly the three accepted peers; nothing to the blocked, pending, group or Note to Self"
        )
        XCTAssertEqual(puts(rose).count, 3, "one batch per accepted peer")
        for peer in audience.accepted {
            let batches = try rose.batches(to: peer.aci)
            XCTAssertEqual(batches.count, 1)
            XCTAssertEqual(batches.first?.timestamp, timestamp)
            XCTAssertEqual(batches.first?.messages.map(\.type), ["story"], "envelope type story on every device")
        }
        XCTAssertTrue(try rose.batches(to: audience.blocked).isEmpty)
        XCTAssertTrue(try rose.batches(to: audience.pending).isEmpty)
        XCTAssertEqual(
            try plaintext(from: rose, to: audience.accepted[0]),
            Self.expected(timestamp: timestamp, background: "#3E6B14")
        )
    }

    /// The production receive path takes the posted envelope as a story: the peer's store holds it.
    func testAPeerReceivesThePostedEnvelopeAsAStory() async throws {
        let audience = try await audience()
        let rose = audience.rose
        let jonas = audience.accepted[1]

        let timestamp = try await rose.sender.sendStory(
            text: ContentDocument.StoryText(body: Self.body, background: "#3E6B14", font: "display")
        )
        _ = try await jonas.processor.process(MessagingFixture.lastEnvelope(from: rose, to: jonas))

        let stored = try StoryStore(database: jonas.database).records()
        XCTAssertEqual(stored.map(\.authorAci), [rose.aci])
        XCTAssertEqual(stored.first?.content.timestamp, timestamp)
        XCTAssertEqual(stored.first?.content.body, Self.body)
        XCTAssertEqual(stored.first?.content.background, "#3E6B14")
        XCTAssertEqual(stored.first?.content.font, "display")
    }

    // MARK: - AC2 (the document half)

    func testOceanAndAnotherFontAreWhatTheDocumentSays() async throws {
        let audience = try await audience()

        let timestamp = try await audience.rose.sender.sendStory(
            text: ContentDocument.StoryText(body: Self.body, background: "#1F5F8B", font: "mono")
        )

        XCTAssertEqual(
            try plaintext(from: audience.rose, to: audience.accepted[0]),
            Self.expected(timestamp: timestamp, background: "#1F5F8B", font: "mono")
        )
    }

    func testAnInvalidStoryIsRefusedBeforeAnythingIsSent() async throws {
        let audience = try await audience()

        for (text, link) in [
            (ContentDocument.StoryText(body: "x", background: "#FFFFFF", font: "display"), nil),
            (ContentDocument.StoryText(body: "x", background: "#3E6B14", font: "display"), "http://example.com"),
        ] {
            do {
                try await audience.rose.sender.sendStory(text: text, link: link)
                XCTFail("an invalid story was posted")
            } catch {
                XCTAssertEqual(error, .invalidStory)
            }
        }
        XCTAssertEqual(puts(audience.rose), [])
    }

    // MARK: - AC3

    /// One recipient's first PUT answers 409 (a missing device): only that device's bundle is fetched and the story is
    /// re-encrypted for both devices in ONE retry, exactly as for messages.
    func testA409ForOneRecipientRefreshesItsDevicesAndResendsOnce() async throws {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root, clock: clock.clock)
        let identity = IdentityKeyPair.generate()
        let mara = try MessagingFixture.party("mara", in: root, identity: identity, clock: clock.clock)
        let mara2 = try MessagingFixture.party(
            "mara2", in: root, aci: mara.aci, deviceId: 2, identity: identity, clock: clock.clock
        )
        let jonas = try MessagingFixture.party("jonas", in: root, clock: clock.clock)
        try await MessagingFixture.connect(rose, to: mara, upload: MessagingFixture.publish(mara))
        try await MessagingFixture.connect(rose, to: jonas, upload: MessagingFixture.publish(jonas))
        let upload2 = try await MessagingFixture.publish(mara2)
        try rose.server.on(
            "GET /v1/keys/\(mara.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: mara2.registrationId),
            ])
        )
        rose.server.replace(
            rose.putMessages(to: mara.aci),
            .json(409, #"{"missingDevices":[2],"extraDevices":[]}"#),
            .json(200, "{}")
        )
        _ = try rose.conversations.openOrCreateDirectConversation(aci: mara.aci)
        _ = try rose.conversations.openOrCreateDirectConversation(aci: jonas.aci)

        let timestamp = try await rose.sender.sendStory(
            text: ContentDocument.StoryText(body: Self.body, background: "#3E6B14", font: "display")
        )

        let batches = try rose.batches(to: mara.aci)
        XCTAssertEqual(batches.count, 2, "the refused batch and exactly one retry")
        XCTAssertEqual(batches.map(\.timestamp), [timestamp, timestamp], "the retry is the same story")
        XCTAssertEqual(batches[0].messages.map(\.destinationDeviceId), [1])
        XCTAssertEqual(Set(batches[1].messages.map(\.destinationDeviceId)), [1, 2])
        XCTAssertEqual(Set(batches[1].messages.map(\.type)), ["story"])
        XCTAssertEqual(rose.server.requests("GET /v1/keys/\(mara.aci)/2").count, 1, "only that device refreshed")
        XCTAssertEqual(try rose.batches(to: jonas.aci).count, 1, "the other recipient is unaffected")
        XCTAssertEqual(
            try plaintext(from: rose, to: mara2), Self.expected(timestamp: timestamp, background: "#3E6B14"),
            "the new device can read its copy"
        )
    }

    /// A relay failure for one recipient fails the post (no success is claimed) after every recipient was attempted.
    func testARelayFailureThrowsAndNoSuccessIsClaimed() async throws {
        let audience = try await audience()
        let rose = audience.rose
        rose.server.replace(rose.putMessages(to: audience.accepted[0].aci), .json(500, "{}"))

        do {
            try await rose.sender.sendStory(
                text: ContentDocument.StoryText(body: Self.body, background: "#3E6B14", font: "display")
            )
            XCTFail("a failed relay claimed success")
        } catch {
            XCTAssertEqual(error, .network)
        }
        XCTAssertEqual(puts(rose).count, 3, "every recipient was still attempted")
    }

    // MARK: - MSGR-11.174-IOS: bounded fan-out

    /// Every recipient's PUT is held unanswered: all three must be in flight at the SAME time (a serial loop never
    /// sends the second until the first is answered, so only one would ever arrive). Then they are released and the
    /// post succeeds. Waits on the stub's arrival signal, never a sleep or elapsed time.
    func testRecipientsAreSubmittedConcurrently() async throws {
        let audience = try await audience()
        let rose = audience.rose
        let routes = audience.accepted.map { rose.putMessages(to: $0.aci) }
        let inFlight = expectation(description: "every recipient's PUT is in flight at once")
        inFlight.expectedFulfillmentCount = routes.count
        let gate = ReleaseGate()
        for route in routes {
            rose.server.hold(route) { [server = rose.server] in
                inFlight.fulfill()
                if gate.isOpen {
                    server.release(route)
                }
            }
        }

        let post = Task {
            try await rose.sender.sendStory(
                text: ContentDocument.StoryText(
                    body: MessageSenderStoryPostTests.body, background: "#3E6B14", font: "display"
                )
            )
        }
        await fulfillment(of: [inFlight], timeout: 10)
        gate.open()
        for route in routes {
            rose.server.release(route)
        }

        _ = try await post.value
        XCTAssertEqual(puts(rose).count, 3, "one batch per accepted peer")
    }

    func testAnOfflineRelayThrowsNetwork() async throws {
        let audience = try await audience()
        let rose = audience.rose
        for peer in audience.accepted {
            rose.server.replace(rose.putMessages(to: peer.aci), .transportFailure)
        }

        do {
            try await rose.sender.sendStory(
                text: ContentDocument.StoryText(body: Self.body, background: "#3E6B14", font: "display")
            )
            XCTFail("an offline relay claimed success")
        } catch {
            XCTAssertEqual(error, .network)
        }
    }
}

/// Once open, a held route that parks later is answered at once, so a test that timed out never hangs its post.
private final class ReleaseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false

    var isOpen: Bool {
        lock.withLock { opened }
    }

    func open() {
        lock.withLock { opened = true }
    }
}
