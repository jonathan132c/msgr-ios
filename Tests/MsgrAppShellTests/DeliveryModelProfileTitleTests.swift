import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-2.9-IOS AC2 / AC8 (automated part): a new text from a peer whose conversation is still untitled waits — at
/// most `profileWaitBudget` — for the profile its key unlocks, so the local notification's title is the decrypted name;
/// the body stays the generic "New message" (`LocalMessageNotifier.body`), the title is never an aci, and a slow
/// fetch is not cancelled by the wait running out.
@MainActor
final class DeliveryModelProfileTitleTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let key = Data(repeating: 0x5C, count: 32)

    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    /// A text from the peer that shared `key`, stored the way a drain stores it; returns its message id.
    private func storeKeyedText(_ fixture: ShellFixture) throws -> String {
        let outcome = try MessageStore(database: fixture.database).apply(
            .text(timestamp: 1, body: "secret body", quote: nil, profileKey: Self.key),
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(messageID, _) = outcome else { throw CancellationError() }
        return messageID
    }

    private func serveProfile(_ fixture: ShellFixture, name: String) throws {
        let body = try MsgrWire.makeEncoder().encode(ProfileResponse(
            nameCiphertext: ProfileCipher.sealText(name, field: .name, profileKey: Self.key),
            aboutCiphertext: ProfileCipher.sealText("", field: .about, profileKey: Self.key),
            identityKey: "BQ==",
            updatedAt: "v-\(name)",
            avatarUrl: nil
        ))
        fixture.server.on("GET /v1/profile/\(Self.peer)", RouteResponse(status: 200, body: body))
    }

    func testAnUntitledTextWaitsForTheProfileAndNotifiesTheName() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        try serveProfile(fixture, name: "Mara Okafor")
        let arrived = expectation(description: "the profile fetch is in flight")
        fixture.server.hold("GET /v1/profile/\(Self.peer)") { arrived.fulfill() }
        let messageID = try storeKeyedText(fixture)
        let parts = try fixture.deliveryParts(profiles: fixture.profileParts())
        let notifier = RecordingNotifier()
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: notifier,
            sleep: { _ in try await Task.sleep(for: .seconds(30)) }
        )
        delivery.foreground()
        delivery.background()

        let posting = Task { await delivery.newText(messageID: messageID) }
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(notifier.titles, [], "it posted before the profile arrived")
        fixture.server.release("GET /v1/profile/\(Self.peer)")
        await posting.value

        await delivery.pendingProfileLifecycle?.value
        XCTAssertEqual(notifier.titles, ["Mara Okafor"])
        XCTAssertEqual(notifier.messageIDs, [messageID], "the banner must route to the stored message")
        XCTAssertFalse(notifier.titles.contains(Self.peer))
        XCTAssertFalse(notifier.titles.contains { $0.contains("secret") }, "the body reached the notification")
        XCTAssertEqual(
            try MessageStore(database: fixture.database).notificationTitle(messageID: messageID),
            "Mara Okafor"
        )
    }

    func testWhenTheBudgetRunsOutItPostsUnknownAndTheFetchStillCompletes() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        try serveProfile(fixture, name: "Mara Okafor")
        let arrived = expectation(description: "the profile fetch is in flight")
        fixture.server.hold("GET /v1/profile/\(Self.peer)") { arrived.fulfill() }
        let messageID = try storeKeyedText(fixture)
        let profiles = try fixture.profileParts()
        let notifier = RecordingNotifier()
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { [parts = fixture.deliveryParts(profiles: profiles)] _ in parts },
            notifier: notifier,
            sleep: { _ in }
        )
        delivery.foreground()
        delivery.background()
        await fulfillment(of: [arrived], timeout: 5)

        await delivery.newText(messageID: messageID)
        XCTAssertEqual(notifier.titles, ["Unknown"], "the budget is a bound, not a wait for ever")

        fixture.server.release("GET /v1/profile/\(Self.peer)")
        await profiles.refresher.refreshPending()
        await delivery.pendingProfileLifecycle?.value
        XCTAssertEqual(
            try MessageStore(database: fixture.database).notificationTitle(messageID: messageID),
            "Mara Okafor",
            "the fetch was cancelled by the wait"
        )
    }

    func testAnAlreadyTitledConversationDoesNotWait() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let messageID = try storeKeyedText(fixture)
        let profiles = try fixture.profileParts()
        try profiles.peers.rememberUsername(aci: Self.peer, username: XCTUnwrap(Username("mara.42")))
        let notifier = RecordingNotifier()
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { [parts = fixture.deliveryParts(profiles: profiles)] _ in parts },
            notifier: notifier,
            sleep: { _ in XCTFail("a titled conversation waited") }
        )
        delivery.foreground()
        delivery.background()
        await delivery.pendingProfileLifecycle?.value

        await delivery.newText(messageID: messageID)

        XCTAssertEqual(notifier.titles, ["mara.42"])
    }
}
