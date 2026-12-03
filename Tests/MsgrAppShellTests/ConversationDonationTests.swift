import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import Observation
import XCTest
#if canImport(Intents)
    import Intents
#endif

/// MSGR-28.1-IOS AC1 (instrumented half): the share-sheet donation pinned on the SIGNAL. Every send goes through the
/// production composer handlers (`ConversationModel.send()` / `sendAttachment()`) into the REAL
/// `LiveConversationMessaging` (`OutgoingSoundRig`), with a recording donor injected through its `donations` seam: an
/// accepted text or attachment donates its conversation's id exactly once; an empty composer and a refused send donate
/// nothing. The live donor's intent carries the conversation id and title only. Every wait is on the donor's own
/// record or the model's own failure flag — never a sleep.
@MainActor
final class ConversationDonationTests: XCTestCase {
    func testAnAcceptedTextDonatesItsConversationExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)

        let donated = rig.donations.donated("the accepted text donated its conversation")
        model.draft = "See you at 6"
        model.send()
        await fulfillment(of: [donated], timeout: 30)

        XCTAssertEqual(rig.donations.donations.map(\.conversationID), [rig.directID])
        let donation = try XCTUnwrap(rig.donations.donations.first)
        XCTAssertFalse(donation.title?.contains(rig.peer.credential.aci) ?? false, "a donation never carries an aci")
        XCTAssertFalse(donation.title?.contains("See you at 6") ?? false, "a donation never carries the message")

        let again = rig.donations.donated("the second accepted text donated again", times: 2)
        model.draft = "Running late"
        model.send()
        await fulfillment(of: [again], timeout: 30)
        XCTAssertEqual(rig.donations.donations.map(\.conversationID), [rig.directID, rig.directID])
    }

    func testAnAcceptedGroupTextDonatesItsConversationExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        // A group whose only member is this account: the group path accepts the text without any recipient device.
        try rig.saveGroup(members: [rig.me.credential.aci], senderKeyDistributed: true)
        let model = rig.model(OutgoingSoundRig.groupConversationID)

        let donated = rig.donations.donated("the group text donated its conversation")
        model.draft = "Meeting moved"
        model.send()
        await fulfillment(of: [donated], timeout: 30)

        XCTAssertEqual(
            rig.donations.donations,
            [ConversationDonation(conversationID: OutgoingSoundRig.groupConversationID, title: "Book club")],
            "the group branch returns early; it must still donate exactly once"
        )
    }

    func testAnAcceptedNoteToSelfTextDonatesItsConversationExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        try ConversationStore(database: rig.me.database).ensureNoteToSelf()
        let model = rig.model(ConversationStore.noteToSelfID)

        let donated = rig.donations.donated("the Note to Self text donated its conversation")
        model.draft = "Buy milk"
        model.send()
        await fulfillment(of: [donated], timeout: 30)

        XCTAssertEqual(rig.donations.donations.map(\.conversationID), [ConversationStore.noteToSelfID])
    }

    func testAnAcceptedAttachmentDonatesItsConversationExactlyOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.scriptUpload(.json(200, rig.uploadTarget()))
        rig.me.server.on(OutgoingSoundRig.objectRoute, RouteResponse(status: 200, body: Data()))
        let model = rig.model(rig.directID)

        let donated = rig.donations.donated("the accepted attachment donated its conversation")
        model.pickAttachment(OutgoingSoundRig.document())
        model.sendAttachment()
        await fulfillment(of: [donated], timeout: 30)

        XCTAssertEqual(rig.donations.donations.map(\.conversationID), [rig.directID])
        XCTAssertEqual(rig.me.server.requests(rig.peerMessagesRoute).count, 1, "the attachment reached the relay")
    }

    func testAnEmptyComposerDonatesNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)

        // Both guards return before any task starts: the messaging layer is never reached.
        model.draft = "  \n "
        model.send()
        model.sendAttachment()

        XCTAssertEqual(rig.donations.donations, [])
    }

    func testARefusedTextDonatesNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        // A peer whose prekeys the relay cannot serve: the send throws.
        let unreachable = try ConversationStore(database: rig.me.database)
            .openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        let model = rig.model(unreachable)

        model.draft = "Hello?"
        model.send()
        await observed("the refused text set sendFailed") { model.sendFailed }

        XCTAssertEqual(rig.donations.donations, [], "a refused text must not be donated")
    }

    func testATooLargeAttachmentDonatesNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        let model = rig.model(rig.directID)

        // The model refuses it synchronously, before any task or messaging call.
        model.pickAttachment(OutgoingSoundRig.document(byteCount: AttachmentLimits.maxCiphertextBytes))
        model.sendAttachment()

        XCTAssertEqual(model.attachmentNotice, ConversationPresenter.tooLargeText)
        XCTAssertEqual(rig.donations.donations, [])
    }

    func testAnAttachmentTheMessagingLayerRefusesDonatesNothing() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.scriptUpload(.json(500, #"{"error":"INTERNAL"}"#))
        let model = rig.model(rig.directID)

        model.pickAttachment(OutgoingSoundRig.document())
        model.sendAttachment()
        await observed("the refused attachment set sendFailed") { model.sendFailed }

        XCTAssertEqual(rig.me.server.requests(OutgoingSoundRig.uploadRoute).count, 1, "the refusal came from the relay")
        XCTAssertEqual(rig.donations.donations, [], "a refused attachment must not be donated")
    }

    #if canImport(Intents)
        func testTheDonatedIntentCarriesTheConversationIdentityAndNothingElse() {
            let intent = IntentConversationDonor.intent(
                for: ConversationDonation(conversationID: "conversation-42", title: "Mara")
            )

            XCTAssertEqual(intent.conversationIdentifier, "conversation-42")
            XCTAssertEqual(intent.speakableGroupName?.spokenPhrase, "Mara")
            XCTAssertEqual(intent.recipients ?? [], [], "no recipient: no aci, number or contact handle")
            XCTAssertNil(intent.sender)
            XCTAssertNil(intent.content, "no message text")
            XCTAssertNil(intent.serviceName)
            XCTAssertEqual(intent.attachments ?? [], [])
        }

        func testAnUntitledConversationIsDonatedWithoutAName() {
            let intent = IntentConversationDonor.intent(for: ConversationDonation(conversationID: "c", title: nil))

            XCTAssertEqual(intent.conversationIdentifier, "c")
            XCTAssertNil(intent.speakableGroupName)
        }

        /// MSGR-11.209-IOS: the donated interaction is grouped under its conversation id, the group `removeDonations`
        /// deletes; it stays an outgoing interaction of the same intent.
        func testTheDonatedInteractionIsGroupedUnderItsConversationID() throws {
            let interaction = IntentConversationDonor.interaction(
                for: ConversationDonation(conversationID: "conversation-42", title: "Mara")
            )

            XCTAssertEqual(interaction.groupIdentifier, "conversation-42")
            XCTAssertEqual(interaction.direction, .outgoing)
            let intent = try XCTUnwrap(interaction.intent as? INSendMessageIntent)
            XCTAssertEqual(intent.conversationIdentifier, "conversation-42")
        }
    #endif

    // MARK: - MSGR-11.209-IOS: Block and Report withdraw the conversation's donations

    func testASuccessfulBlockRemovesTheConversationsDonationsOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.me.server.on(Self.blockRoute(rig), RouteResponse(status: 204, body: Data()))

        try await rig.live.block(conversationID: rig.directID)

        XCTAssertEqual(rig.donations.removedConversationIDs, [rig.directID])
        XCTAssertEqual(rig.donations.donations, [], "blocking donates nothing")
    }

    func testASuccessfulReportRemovesTheConversationsDonationsOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.me.server.on(Self.blockRoute(rig), RouteResponse(status: 204, body: Data()))

        try await rig.live.report(conversationID: rig.directID)

        XCTAssertEqual(rig.donations.removedConversationIDs, [rig.directID])
    }

    func testARefusedBlockKeepsTheConversationsDonations() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.me.server.on(Self.blockRoute(rig), .json(500, #"{"error":"INTERNAL"}"#))

        do {
            try await rig.live.block(conversationID: rig.directID)
            XCTFail("the server refused the block")
        } catch {}
        do {
            try await rig.live.report(conversationID: rig.directID)
            XCTFail("the server refused the report's block")
        } catch {}

        XCTAssertEqual(rig.donations.removedConversationIDs, [], "nothing is withdrawn before the server's 2xx")
    }

    func testUnblockAndAcceptRemoveNoDonations() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        rig.me.server.on(
            "DELETE /v1/accounts/blocks/\(rig.peer.credential.aci)",
            RouteResponse(status: 204, body: Data())
        )

        try await rig.live.unblock(conversationID: rig.directID)
        try? await rig.live.acceptRequest(conversationID: rig.directID)

        XCTAssertEqual(rig.donations.removedConversationIDs, [])
    }

    /// The peer's block route on `me`'s relay stub.
    private static func blockRoute(_ rig: OutgoingSoundRig) -> String {
        "PUT /v1/accounts/blocks/\(rig.peer.credential.aci)"
    }

    /// Waits (bounded, named) until `predicate` holds on the model's observed state.
    private func observed(_ description: String, _ predicate: @escaping @MainActor () -> Bool) async {
        let signal = expectation(description: description)
        let observer = DonationObservation(predicate: predicate, signal: signal)
        observer.arm()
        await fulfillment(of: [signal], timeout: 30)
    }
}

/// Records every donation (MSGR-28.1-IOS) and fulfils the waiters once the count they asked for is reached.
final class RecordingConversationDonor: ConversationDonating, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ConversationDonation] = []
    private var waiters: [(expectation: XCTestExpectation, times: Int)] = []

    private var removed: [String] = []

    var donations: [ConversationDonation] {
        lock.withLock { recorded }
    }

    /// Every `removeDonations` call's conversation id, in order (MSGR-11.209-IOS).
    var removedConversationIDs: [String] {
        lock.withLock { removed }
    }

    func removeDonations(conversationID: String) async {
        lock.withLock { removed.append(conversationID) }
    }

    func donate(_ donation: ConversationDonation) async {
        let due = lock.withLock {
            recorded.append(donation)
            let count = recorded.count
            let due = waiters.filter { $0.times <= count }.map(\.expectation)
            waiters.removeAll { $0.times <= count }
            return due
        }
        due.forEach { $0.fulfill() }
    }

    /// Fulfilled once `times` donations have been recorded.
    func donated(_ description: String, times: Int = 1) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: description)
        let reached = lock.withLock {
            if recorded.count < times {
                waiters.append((expectation, times))
            }
            return recorded.count >= times
        }
        if reached {
            expectation.fulfill()
        }
        return expectation
    }
}

@MainActor
private final class DonationObservation {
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
