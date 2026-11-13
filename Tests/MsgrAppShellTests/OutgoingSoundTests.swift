import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import Observation
import XCTest

/// MSGR-20.2-IOS: the outgoing cue pinned on the SIGNAL. Every send goes through the production composer handlers
/// (`ConversationModel.send()` / `sendAttachment()`) into the REAL `LiveConversationMessaging` over an encrypted store
/// and a relay stub, with the fake player injected through its `sounds` seam: an accepted text or attachment plays
/// `message_outgoing` exactly once; an empty composer, a refused send and a later delivery receipt play nothing. Every
/// wait is on the fake's own cue, the model's own failure flag or the drain's return — never a sleep.
@MainActor
final class OutgoingSoundTests: XCTestCase {
    // MARK: - Accepted sends (AC1)

    func testAnAcceptedTextPlaysTheOutgoingCueExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)

        let played = rig.sounds.outgoingPlayed("the accepted text played the outgoing cue")
        model.draft = "See you at 6"
        model.send()
        await fulfillment(of: [played], timeout: 30)

        XCTAssertEqual(rig.sounds.outgoingCount, 1, "an accepted text must play message_outgoing exactly once")
        XCTAssertEqual(rig.sounds.incomingCount, 0)
        XCTAssertFalse(model.sendFailed)
        XCTAssertEqual(try rig.outgoing("See you at 6", in: rig.directID).status, .sent)
        XCTAssertEqual(rig.me.server.requests(rig.peerMessagesRoute).count, 1, "the text reached the relay once")

        let again = rig.sounds.outgoingPlayed("the second accepted text played its own cue", times: 2)
        model.draft = "Running late"
        model.send()
        await fulfillment(of: [again], timeout: 30)
        XCTAssertEqual(rig.sounds.outgoingCount, 2, "each accepted send plays exactly one cue")
    }

    func testAnAcceptedNoteToSelfTextPlaysTheOutgoingCueExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        try ConversationStore(database: rig.me.database).ensureNoteToSelf()
        let model = rig.model(ConversationStore.noteToSelfID)

        let played = rig.sounds.outgoingPlayed("the Note to Self text played the outgoing cue")
        model.draft = "Buy milk"
        model.send()
        await fulfillment(of: [played], timeout: 30)

        XCTAssertEqual(rig.sounds.outgoingCount, 1)
        XCTAssertEqual(try rig.outgoing("Buy milk", in: ConversationStore.noteToSelfID).status, .sent)
    }

    func testAnAcceptedGroupTextPlaysTheOutgoingCueExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        // A group whose only member is this account: the group path accepts the text without any recipient device.
        try rig.saveGroup(members: [rig.me.credential.aci], senderKeyDistributed: true)
        let model = rig.model(OutgoingSoundRig.groupConversationID)

        let played = rig.sounds.outgoingPlayed("the group text played the outgoing cue")
        model.draft = "Meeting moved"
        model.send()
        await fulfillment(of: [played], timeout: 30)

        XCTAssertEqual(rig.sounds.outgoingCount, 1, "the group branch returns early; it must still cue exactly once")
        XCTAssertEqual(try rig.outgoing("Meeting moved", in: OutgoingSoundRig.groupConversationID).status, .sent)
    }

    func testAnAcceptedAttachmentPlaysTheOutgoingCueExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.scriptUpload(.json(200, rig.uploadTarget()))
        rig.me.server.on(OutgoingSoundRig.objectRoute, RouteResponse(status: 200, body: Data()))
        let model = rig.model(rig.directID)

        let played = rig.sounds.outgoingPlayed("the accepted attachment played the outgoing cue")
        model.pickAttachment(OutgoingSoundRig.document())
        model.sendAttachment()
        await fulfillment(of: [played], timeout: 30)

        XCTAssertEqual(rig.sounds.outgoingCount, 1, "an accepted attachment must play message_outgoing exactly once")
        XCTAssertEqual(rig.me.server.requests(OutgoingSoundRig.objectRoute).count, 1, "the ciphertext was uploaded")
        XCTAssertEqual(rig.me.server.requests(rig.peerMessagesRoute).count, 1, "the attachment reached the relay")
        XCTAssertNil(model.attachmentNotice)
        XCTAssertFalse(model.sendFailed)
    }

    // MARK: - Silence (AC2)

    func testAnEmptyComposerPlaysNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)

        // Neither text nor an attachment: both guards return before any task starts, so there is no later effect to
        // wait for — the messaging layer is never reached.
        model.draft = "  \n "
        model.send()
        model.sendAttachment()

        XCTAssertEqual(rig.sounds.outgoingCount, 0, "an empty composer must not sound")
        XCTAssertTrue(rig.me.server.requests.isEmpty, "an empty composer reached the network")
    }

    func testARefusedTextPlaysNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        // A peer whose prekeys the relay cannot serve: the send throws.
        let unreachable = try ConversationStore(database: rig.me.database)
            .openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        let model = rig.model(unreachable)

        model.draft = "Hello?"
        model.send()
        await observed("the refused text set sendFailed") { model.sendFailed }

        XCTAssertEqual(rig.sounds.outgoingCount, 0, "a refused text must not sound")
    }

    func testARefusedGroupTextPlaysNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        // The roster cannot be refreshed and the sender key is still owed: the group path refuses (`.network`).
        try rig.saveGroup(members: [rig.me.credential.aci, rig.peer.credential.aci], senderKeyDistributed: false)
        let model = rig.model(OutgoingSoundRig.groupConversationID)

        model.draft = "Anyone?"
        model.send()
        await observed("the refused group text set sendFailed") { model.sendFailed }

        XCTAssertEqual(rig.sounds.outgoingCount, 0, "a refused group text must not sound")
    }

    func testATooLargeAttachmentPlaysNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)

        // The model refuses it synchronously, before any task or messaging call.
        model.pickAttachment(OutgoingSoundRig.document(byteCount: AttachmentLimits.maxCiphertextBytes))
        model.sendAttachment()

        XCTAssertEqual(model.attachmentNotice, ConversationPresenter.tooLargeText)
        XCTAssertEqual(rig.sounds.outgoingCount, 0, "a refused attachment must not sound")
        XCTAssertTrue(rig.me.server.requests(OutgoingSoundRig.uploadRoute).isEmpty)
    }

    func testAnAttachmentTheMessagingLayerRefusesPlaysNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.scriptUpload(.json(500, #"{"error":"INTERNAL"}"#))
        let model = rig.model(rig.directID)

        model.pickAttachment(OutgoingSoundRig.document())
        model.sendAttachment()
        await observed("the refused attachment set sendFailed") { model.sendFailed }

        XCTAssertEqual(rig.me.server.requests(OutgoingSoundRig.uploadRoute).count, 1, "the refusal came from the relay")
        XCTAssertEqual(rig.sounds.outgoingCount, 0, "a refused attachment must not sound")
    }

    func testARateLimitedAttachmentPlaysNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.scriptUpload(RouteResponse(status: 429, headers: ["Retry-After": "30"]))
        let model = rig.model(rig.directID)

        model.pickAttachment(OutgoingSoundRig.document())
        model.sendAttachment()
        await observed("the rate-limited attachment showed its notice") {
            model.attachmentNotice != nil || model.sendFailed
        }

        XCTAssertNotEqual(model.attachmentNotice, ConversationPresenter.tooLargeText)
        XCTAssertEqual(rig.sounds.outgoingCount, 0, "a rate-limited attachment must not sound")
    }

    func testADeliveryReceiptAfterAnAcceptedSendPlaysNothingMore() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)
        let played = rig.sounds.outgoingPlayed("the accepted text played the outgoing cue")
        model.draft = "Got your note"
        model.send()
        await fulfillment(of: [played], timeout: 30)
        XCTAssertEqual(rig.sounds.outgoingCount, 1)

        // The peer decrypts the real envelope and answers with its delivery receipt; this device drains it through the
        // production DeliveryModel → DeliveryCoordinator → EnvelopeProcessor, wired to the SAME player.
        let receipt = try await rig.peerReceivesLastText()
        try rig.serveToMe(receipt)
        _ = try await rig.delivery().handlePush()

        XCTAssertEqual(
            try rig.outgoing("Got your note", in: rig.directID).status,
            .delivered,
            "the receipt was never applied, so this test would pin nothing"
        )
        XCTAssertEqual(rig.sounds.outgoingCount, 1, "a delivery receipt must not play another outgoing cue")
        XCTAssertEqual(rig.sounds.incomingCount, 0, "a delivery receipt is not an incoming message")
    }

    func testAnEditPlaysNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)
        let played = rig.sounds.outgoingPlayed("the accepted text played the outgoing cue")
        model.draft = "Lunch at 12"
        model.send()
        await fulfillment(of: [played], timeout: 30)

        let messageID = try rig.outgoing("Lunch at 12", in: rig.directID).id
        try await rig.live.sendEdit(conversationID: rig.directID, messageID: messageID, body: "Lunch at 1")

        XCTAssertEqual(rig.me.server.requests(rig.peerMessagesRoute).count, 2, "the edit reached the relay")
        XCTAssertEqual(rig.sounds.outgoingCount, 1, "an edit is not a new send")
    }

    /// Waits (bounded, named) until `predicate` holds on the model's observed state.
    private func observed(_ description: String, _ predicate: @escaping @MainActor () -> Bool) async {
        let signal = expectation(description: description)
        let observer = OutgoingObservation(predicate: predicate, signal: signal)
        observer.arm()
        await fulfillment(of: [signal], timeout: 30)
    }
}

@MainActor
private final class OutgoingObservation {
    let predicate: @MainActor () -> Bool
    let signal: XCTestExpectation
    private var done = false

    init(predicate: @escaping @MainActor () -> Bool, signal: XCTestExpectation) {
        self.predicate = predicate
        self.signal = signal
    }

    func arm() {
        guard !done else { return }
        let satisfied = withObservationTracking { predicate() } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        if satisfied {
            done = true
            signal.fulfill()
        }
    }
}
