import Foundation
import GRDB
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS AC2 + AC3, through the production receive path: Alice (whose conversation with Bob predates profiles)
/// saves a profile, her next real LibSignalClient-encrypted text carries her profile key, Bob's `DeliveryCoordinator`
/// drain applies it, and Bob's `ProfileRefresher` — triggered by the coordinator, not by the test — fetches and
/// decrypts the profile. Bob's chat row, conversation header, initials and notification-title lookup follow live.
final class ProfileLifecycleTests: XCTestCase {
    private var directory: URL?
    private var coordinator: DeliveryCoordinator?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        await coordinator?.disconnect()
        coordinator = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice with a profile key wired into her `MessageSender`, Bob, and Bob's untitled conversation with Alice from a
    /// text Alice sent BEFORE she had a key (an existing build-8 conversation).
    private struct World {
        let alice: MessagingParty
        let bob: MessagingParty
        let aliceConversation: String
        let bobConversation: String
        let aliceProfiles: ProfileStore
        let bobPeers: PeerProfileStore
        let clock: Locked<Date>
    }

    private func world() async throws -> World {
        let root = try XCTUnwrap(directory)
        let keyBox = Locked<Data?>(nil)
        let alice = try MessagingFixture.party("alice", in: root, localProfileKey: { keyBox.value })
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let aliceConversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)

        // Before profiles: a keyless text makes Bob's conversation, untitled ("Unknown").
        try await alice.sender.sendText(conversationID: aliceConversation, body: "from build 8")
        guard case let .storedText(oldMessage, _) = try await bob.processor.process(
            MessagingFixture.lastEnvelope(from: alice, to: bob)
        ) else {
            XCTFail("the setup text did not store")
            throw CancellationError()
        }
        let found = try await bob.database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT conversation_id FROM messages WHERE id = ?", arguments: [oldMessage])
        }
        let bobConversation = try XCTUnwrap(found)
        XCTAssertNil(try bob.messages.snapshot(conversationID: bobConversation).title)
        // A build-8 conversation is an accepted chat (v10_interactions_requests backfills it so); the text above made
        // it a message request (MSGR-5.7-IOS), which the chat list would not show.
        try bob.conversations.acceptRequest(conversationID: bobConversation)

        // Alice upgrades: one key, wired into her sender.
        let aliceProfiles = ProfileStore(database: alice.database)
        keyBox.mutate { $0 = try? aliceProfiles.ensureLocalProfileKey() }
        return World(
            alice: alice,
            bob: bob,
            aliceConversation: aliceConversation,
            bobConversation: bobConversation,
            aliceProfiles: aliceProfiles,
            bobPeers: PeerProfileStore(database: bob.database),
            clock: Locked(Date(timeIntervalSince1970: 1_800_000_000))
        )
    }

    /// Alice saves `name` against her stub; returns the `GET /profile` answer Bob's server will serve (what Alice's
    /// `PUT /profile` actually sent).
    private func save(_ name: String, in world: World) async throws -> RouteResponse {
        world.alice.server.replace("PUT /v1/profile", ProtocolFixture.accepted)
        // MSGR-33.7-IOS: this lifecycle is about the name, so Alice's screenshot setting reads as unreadable (nil).
        let manager = ProfileManager(
            profiles: world.aliceProfiles,
            client: world.alice.server.client,
            screenshotsAllowed: { nil }
        )
        try await manager.save(name: ProfileName(name), about: .empty, avatar: nil)
        let put = try XCTUnwrap(world.alice.server.requests("PUT /v1/profile").last?.httpBody)
        let sent = try MsgrWire.makeDecoder().decode(ProfileWriteRequest.self, from: put)
        let response = ProfileResponse(
            nameCiphertext: sent.nameCiphertext,
            aboutCiphertext: sent.aboutCiphertext,
            identityKey: "BQ==",
            updatedAt: "v-\(name)",
            avatarUrl: nil
        )
        return try RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(response))
    }

    /// Waits (bounded) until Bob's live conversation observation shows `title`.
    private func waitForTitle(_ title: String, _ world: World, _ trigger: () async throws -> Void) async throws {
        let seen = expectation(description: "Bob's conversation is titled \(title)")
        let stream = world.bob.messages.conversation(world.bobConversation)
        let watcher = Task {
            for try await snapshot in stream where snapshot.title == title {
                seen.fulfill()
                return
            }
        }
        try await trigger()
        await fulfillment(of: [seen], timeout: 10)
        watcher.cancel()
    }

    private func assertSurfaces(_ name: String, _ world: World, messageID: String) throws {
        let bob = world.bob
        XCTAssertEqual(try bob.messages.snapshot(conversationID: world.bobConversation).title, name, "header")
        let row = try bob.conversations.snapshot(ChatListQuery()).entries.first { $0.id == world.bobConversation }
        XCTAssertEqual(row?.title, name, "chat row")
        XCTAssertEqual(try bob.messages.notificationTitle(messageID: messageID), name, "notification title")
        XCTAssertEqual(
            try AvatarMonogram.initials(for: XCTUnwrap(row?.title)),
            AvatarMonogram.initials(for: name),
            "initials"
        )
        for title in try [row?.title, bob.messages.snapshot(conversationID: world.bobConversation).title] {
            XCTAssertNotEqual(title, world.alice.aci, "an aci was substituted")
            XCTAssertFalse(title?.hasPrefix("+") ?? false, "a number was substituted")
        }
        XCTAssertEqual(
            try ProtocolFixture.directConversations(bob.database),
            1,
            "a duplicate conversation appeared"
        )
    }

    // MARK: - AC2 + AC3

    func testAFailedFetchIsRetriedByTheLifecycleAndANameChangeRefreshesTheSameSurfaces() async throws {
        let world = try await world()
        let alice = world.alice
        let bob = world.bob
        let profile = try await save("Alice Liddell", in: world)
        let profileRoute = "GET /v1/profile/\(alice.aci)"
        bob.server.on(profileRoute, RouteResponse(status: 503), profile)

        // Alice's next text carries her key (a real encrypted message, delivered through Bob's drain).
        try await alice.sender.sendText(conversationID: world.aliceConversation, body: "now with a profile")
        let sendsAfterKeyShare = try alice.batches(to: bob.aci).count
        let envelope = try MessagingFixture.lastEnvelope(from: alice, to: bob)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([envelope], more: false))
        bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        let refresher = ProfileRefresher(
            peers: world.bobPeers,
            client: bob.server.client,
            clock: PreKeyClock { world.clock.value }
        )
        let coordinator = try DeliveryFixture.coordinator(bob, profiles: refresher)
        self.coordinator = coordinator

        let drained = try await coordinator.drain()
        let messageID = try XCTUnwrap(drained.newTexts.first)
        XCTAssertEqual(
            try world.bobPeers.profile(aci: alice.aci)?.profileKey,
            try world.aliceProfiles.localProfileKey()
        )

        // The coordinator started a refresh; joining it observes its result: the 503 is recorded, the title unchanged.
        await refresher.refreshPending()
        XCTAssertEqual(bob.server.requests(profileRoute).count, 1)
        let failed = try XCTUnwrap(try world.bobPeers.profile(aci: alice.aci))
        XCTAssertTrue(failed.needsFetch)
        XCTAssertEqual(failed.fetchAttempts, 1)
        XCTAssertNil(try bob.messages.notificationTitle(messageID: messageID), "nothing invented after a failure")

        // Later (past the backoff), the next drain's own refresh retries and fills the EXISTING conversation.
        world.clock.mutate { $0 = $0.addingTimeInterval(5) }
        try bob.server.replace(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))
        try await waitForTitle("Alice Liddell", world) {
            try await coordinator.drain()
        }
        try assertSurfaces("Alice Liddell", world, messageID: messageID)
        XCTAssertEqual(bob.server.requests(profileRoute).count, 2)
        XCTAssertEqual(try alice.batches(to: bob.aci).count, sendsAfterKeyShare, "the retry needed another key share")

        // Alice renames; Bob's periodic stale refresh picks it up on the same surfaces, without a relaunch.
        try await bob.server.replace(profileRoute, save("Alice L.", in: world))
        world.clock.mutate { $0 = $0.addingTimeInterval(7 * 3600) }
        try await waitForTitle("Alice L.", world) {
            await refresher.refreshStale(olderThan: .seconds(6 * 3600))
        }
        try assertSurfaces("Alice L.", world, messageID: messageID)
        XCTAssertEqual(try alice.batches(to: bob.aci).count, sendsAfterKeyShare)
    }

    func testAKeylessPeerIsNeverFetchedAndTheUsernameStaysTheName() async throws {
        let world = try await world()
        let bob = world.bob
        let carol = UUID().uuidString.lowercased()
        let conversation = try bob.conversations.openOrCreateDirectConversation(
            aci: carol,
            knownUsername: Username("carol.07")
        )
        let refresher = ProfileRefresher(peers: world.bobPeers, client: bob.server.client)

        let result1 = await refresher.refresh(aci: carol)
        XCTAssertEqual(result1, .skipped)
        let result2 = await refresher.refreshPending()
        XCTAssertEqual(result2, 0)
        let result3 = await refresher.refreshStale(olderThan: .zero)
        XCTAssertEqual(result3, 0)
        XCTAssertEqual(bob.server.requests("GET /v1/profile/\(carol)").count, 0, "a keyless peer was fetched")
        XCTAssertEqual(try bob.messages.snapshot(conversationID: conversation).title, "carol.07")
    }

    func testAProfileThatDoesNotOpenUnderTheSharedKeyKeepsTheOldNameAndIsNotRetriedHot() async throws {
        let world = try await world()
        let alice = world.alice
        let bob = world.bob
        let profileRoute = "GET /v1/profile/\(alice.aci)"
        try await bob.server.on(profileRoute, save("Alice Liddell", in: world))
        try world.bobPeers.rememberUsername(aci: alice.aci, username: XCTUnwrap(Username("alice.01")))
        // Bob holds a DIFFERENT key than the one Alice sealed with: he cannot read her profile.
        try world.bobPeers.learnProfileKey(aci: alice.aci, key: Data(repeating: 0x44, count: 32))
        let refresher = ProfileRefresher(peers: world.bobPeers, client: bob.server.client)

        let result4 = await refresher.refreshPending()
        XCTAssertEqual(result4, 0)
        XCTAssertEqual(try bob.messages.snapshot(conversationID: world.bobConversation).title, "alice.01")
        let result5 = await refresher.refreshPending()
        XCTAssertEqual(result5, 0)
        XCTAssertEqual(bob.server.requests(profileRoute).count, 1, "an undecryptable profile was retried hot")
    }

    func testANotFoundProfileKeepsTheUsernameFallback() async throws {
        let world = try await world()
        let alice = world.alice
        let bob = world.bob
        bob.server.on("GET /v1/profile/\(alice.aci)", .json(404, #"{"error":{"code":"NOT_FOUND"}}"#))
        try world.bobPeers.rememberUsername(aci: alice.aci, username: XCTUnwrap(Username("alice.01")))
        try world.bobPeers.learnProfileKey(aci: alice.aci, key: XCTUnwrap(world.aliceProfiles.localProfileKey()))
        let refresher = ProfileRefresher(peers: world.bobPeers, client: bob.server.client)

        let result6 = await refresher.refresh(aci: alice.aci)
        XCTAssertEqual(result6, .noProfile)
        XCTAssertEqual(try bob.messages.snapshot(conversationID: world.bobConversation).title, "alice.01")
        XCTAssertEqual(try world.bobPeers.pendingFetches(now: .max), [])
    }

    // MARK: - Key sharing scope

    func testOnlyTextsShareTheKeyReceiptsAndTypingNever() async throws {
        let world = try await world()
        let alice = world.alice
        let bob = world.bob
        let key = try XCTUnwrap(world.aliceProfiles.localProfileKey())

        // Alice's receipt and typing indicator to Bob carry no key: Bob learns nothing from them.
        try await alice.sender.sendTyping(.started, to: bob.aci)
        _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        XCTAssertNil(try world.bobPeers.profile(aci: alice.aci)?.profileKey, "a typing indicator shared the key")

        try await alice.sender.sendText(conversationID: world.aliceConversation, body: "keyed")
        _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        XCTAssertEqual(try world.bobPeers.profile(aci: alice.aci)?.profileKey, key)
        for message in try XCTUnwrap(alice.batches(to: bob.aci).last).messages {
            XCTAssertNil(message.content.range(of: key), "the raw key reached the server")
        }
    }
}

extension ProtocolFixture {
    /// How many direct conversations `database` holds.
    static func directConversations(_ database: MsgrDatabase) throws -> Int {
        try database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM conversations WHERE kind = 'direct'") ?? 0
        }
    }
}
