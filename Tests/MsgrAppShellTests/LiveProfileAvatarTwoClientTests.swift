import CoreGraphics
import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrProtocol
import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-2.15-IOS AC1 + AC2: the driven two-client proof against a LOCAL RELAY. Opt-in: it runs only under
/// `scripts/profile-avatar-evidence.sh`, which boots a real msgr-server (Postgres, migrations, the log verification
/// sender) and an S3-compatible TLS object store that verifies every SigV4 presigned signature, verifies two
/// registration sessions and hands them over in `MSGR_AVATAR_LIVE_DIR`. Without it the test is skipped, never passed.
///
/// Both clients are composed exactly like the app (`AppEnvironment`, the shell's `ProfileHub`, `LiveProfileEditor`,
/// `LiveConversationMessaging`, `makeDeliveryParts`, `makeChatList`, `makeConversation`); the only test seams are the
/// session that trusts the harness's one self-signed object-store certificate and moving B's last-fetch time back by
/// the 6 h stale window instead of waiting it out. B's chat row and conversation header are rendered by their own
/// SwiftUI views and checked pixel by pixel: P1 is pure green, P2 pure magenta.
final class LiveProfileAvatarTwoClientTests: XCTestCase {
    /// What B's screens must draw at one point of the flow.
    private struct Expected {
        let jpeg: Data
        let color: AvatarPicture.RGB
        let other: AvatarPicture.RGB
        let suffix: String
    }

    /// The registered pair and the run's shared plumbing.
    private struct Run {
        let config: LiveAvatarConfig
        let baseURL: URL
        let session: URLSession
        let evidence: URL
        let alice: LiveAvatarParty
        let bob: LiveAvatarParty
    }

    @MainActor
    func testAPictureSetAndChangedOnAReachesBsChatListAndHeader() async throws {
        guard let directory = ProcessInfo.processInfo.environment["MSGR_AVATAR_LIVE_DIR"] else {
            throw XCTSkip("run scripts/profile-avatar-evidence.sh (it boots the local relay and object store)")
        }
        let run = try await Self.start(directory)
        let p1 = try Expected(
            jpeg: AvatarPicture.jpeg(AvatarPicture.p1), color: AvatarPicture.p1, other: AvatarPicture.p2, suffix: "p1"
        )
        let p2 = try Expected(
            jpeg: AvatarPicture.jpeg(AvatarPicture.p2), color: AvatarPicture.p2, other: AvatarPicture.p1, suffix: "p2"
        )
        var steps: [String: String] = [:]
        let editor = LiveProfileEditor(hub: run.alice.environment.profiles, credential: run.alice.credential)

        // Step 2: A sets P1 through the Profile screen's editor; it must reach the relay, not stay "saved locally".
        let firstKey = try await save(p1.jpeg, editor: editor, run: run)
        steps["2"] = "PASS"

        // Steps 3-4: A texts B (carrying A's profile key); B drains, fetches A's profile and accepts the request.
        let chat = try await share(run)
        let list = run.bob.environment.makeChatList(credential: run.bob.credential)
        list.start()
        defer { list.stop() }
        try await assertRow(list, chat: chat, expected: p1, run: run)
        steps["4-row"] = "PASS"
        try await assertHeader(chat: chat, expected: p1, run: run)
        steps["4-header"] = "PASS"
        XCTAssertEqual(try avatarGets(run), 1)

        // An unchanged profile costs no download: the next stale fetch keeps the cached P1.
        try await Self.nextForegroundFetch(run.bob, peer: run.alice.credential.aci)
        XCTAssertEqual(try avatarGets(run), 1, "an unchanged updatedAt downloaded the avatar again")

        // Step 5: A changes to P2; the relay replaces (and deletes) the P1 object.
        let secondKey = try await save(p2.jpeg, editor: editor, run: run)
        XCTAssertNotEqual(secondKey, firstKey, "a changed picture re-sent the old object key")

        // Step 6: B's next fetch (the foreground after the stale window) shows P2 on both surfaces, not P1.
        try await Self.nextForegroundFetch(run.bob, peer: run.alice.credential.aci)
        try await assertRow(list, chat: chat, expected: p2, run: run)
        steps["6-row"] = "PASS"
        try await assertHeader(chat: chat, expected: p2, run: run)
        steps["6-header"] = "PASS"
        XCTAssertEqual(try avatarGets(run), 2, "the changed profile must cost exactly one more download")
        let deleted = try ObjectStoreRequest.read(run.config.objectLog)
            .contains { $0.method == "DELETE" && $0.key == firstKey && $0.signature == "valid" }
        XCTAssertTrue(deleted, "the relay never deleted the replaced P1 object")

        try JSONSerialization.data(withJSONObject: ["steps": steps], options: [.sortedKeys])
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent("result.json"))
    }

    // MARK: - Steps

    private static func start(_ directory: String) async throws -> Run {
        let config = try LiveAvatarConfig.load(directory)
        let baseURL = try XCTUnwrap(URL(string: config.baseURL))
        let session = try PinnedCertificateDelegate.session(
            pinning: Data(contentsOf: URL(fileURLWithPath: config.certificateDER))
        )
        let root = URL(fileURLWithPath: directory).appendingPathComponent("clients", isDirectory: true)
        let alice = try await LiveAvatarParty.register(
            name: "a", sessionId: config.sessionA, baseURL: baseURL, session: session, root: root
        )
        let bob = try await LiveAvatarParty.register(
            name: "b", sessionId: config.sessionB, baseURL: baseURL, session: session, root: root
        )
        return Run(
            config: config,
            baseURL: baseURL,
            session: session,
            evidence: URL(fileURLWithPath: config.evidenceDir, isDirectory: true),
            alice: alice,
            bob: bob
        )
    }

    /// A saves `jpeg` as their picture; it must be uploaded (presigned PUT, signature verified, no Authorization) and
    /// `PUT /profile` accepted. Returns the stored object key.
    @MainActor
    private func save(_ jpeg: Data, editor: LiveProfileEditor, run: Run) async throws -> String {
        let saved = try await editor.save(EditableProfile(name: "Avery Proof", about: "", avatar: jpeg))
        XCTAssertEqual(saved, .uploaded, "A's picture never reached the relay")
        let key = try XCTUnwrap(try ProfileStore(database: run.alice.database).localProfile()?.avatarKey)
        let puts = try ObjectStoreRequest.read(run.config.objectLog).filter { $0.method == "PUT" && $0.key == key }
        XCTAssertEqual(puts.count, 1, "expected one upload of the avatar object")
        XCTAssertEqual(puts.first?.signature, "valid")
        XCTAssertEqual(puts.first?.authorization, false, "the avatar PUT carried an Authorization header")
        XCTAssertEqual(puts.first?.status, 200)
        return key
    }

    /// A sends B a text; B drains it through the shell's delivery parts, refreshes the profiles the drain owes and
    /// accepts the message request. Returns B's conversation with A.
    @MainActor
    private func share(_ run: Run) async throws -> String {
        let aliceChat = try ConversationStore(database: run.alice.database)
            .openOrCreateDirectConversation(aci: run.bob.credential.aci)
        try await run.alice.environment.makeLiveMessaging(credential: run.alice.credential).sendText(
            conversationID: aliceChat, body: "hello", quoteMessageID: nil, linkPreview: nil
        )
        let bob = run.bob
        let hooks = DeliveryModel.Hooks(afterDrain: {}, onNewText: { _ in }, onReplaced: {}, onAttachmentAcked: {})
        let parts = try bob.environment.makeDeliveryParts(
            hooks: hooks,
            client: MsgrClient(baseURL: run.baseURL, credential: bob.credential, session: run.session),
            credential: bob.credential
        )
        let drained = try await parts.coordinator.drain()
        XCTAssertEqual(drained.newTexts.count, 1, "B never received A's text")
        try await bob.environment.profiles.parts(for: bob.credential).refresher.refreshPending()
        let aliceAci = run.alice.credential.aci.lowercased()
        let found: String? = try await bob.database.queue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT id FROM conversations WHERE kind = 'direct' AND recipient_aci = ?",
                arguments: [aliceAci]
            )
        }
        let chat = try XCTUnwrap(found, "B has no conversation with A")
        try await bob.environment.makeLiveMessaging(credential: bob.credential).acceptRequest(conversationID: chat)
        return chat
    }

    /// The foreground's profile work (`DeliveryModel.runProfileLifecycle`) once `ProfileHub.staleAfter` has passed
    /// since `party`'s last fetch of `peer` — the time is moved back instead of waited out — and proves it fetched.
    private static func nextForegroundFetch(_ party: LiveAvatarParty, peer: String) async throws {
        let profiles = try party.environment.profiles.parts(for: party.credential)
        let stale = ProfileHub.staleAfter.components.seconds * 1000 + 60000
        let before: Int64 = try await party.database.queue.write { db in
            try db.execute(
                sql: "UPDATE peer_profiles SET fetched_at = fetched_at - ? WHERE aci = ?",
                arguments: [stale, peer.lowercased()]
            )
            return try Int64.fetchOne(
                db, sql: "SELECT fetched_at FROM peer_profiles WHERE aci = ?", arguments: [peer.lowercased()]
            ) ?? 0
        }
        await DeliveryModel.runProfileLifecycle(profiles)
        let after = try XCTUnwrap(try profiles.peers.profile(aci: peer.lowercased())?.fetchedAt)
        XCTAssertGreaterThan(after, before, "the foreground did not fetch the stale profile")
    }

    /// B's chat list (`makeChatList`) shows A's row with `expected`, and the row's own view draws it.
    @MainActor
    private func assertRow(_ list: ChatListModel, chat: String, expected: Expected, run: Run) async throws {
        let row = try await eventually("B's chat row for A carrying \(expected.suffix)") {
            list.rows.first { $0.id == chat && $0.avatar == expected.jpeg }
        }
        XCTAssertTrue(row.hasAvatarPicture)
        XCTAssertEqual(row.name, "Avery Proof")
        let file = "b-chat-row-\(expected.suffix).png"
        let image = try AvatarPicture.render(
            ConversationRowView(row: row, folders: [], onOpen: {}, onAssign: { _ in }),
            width: 390,
            to: run.evidence.appendingPathComponent(file)
        )
        XCTAssertGreaterThan(AvatarPicture.count(expected.color, in: image), 500, "\(file): the picture is not drawn")
        XCTAssertEqual(AvatarPicture.count(expected.other, in: image), 0, "\(file): the other picture is still drawn")
    }

    /// Opens the conversation as the app does (`makeConversation`, whose start also refreshes a stale profile) and
    /// checks its header view draws `expected`.
    @MainActor
    private func assertHeader(chat: String, expected: Expected, run: Run) async throws {
        let conversation = run.bob.environment.makeConversation(conversationID: chat, credential: run.bob.credential)
        conversation.start()
        defer { conversation.stop() }
        let header = try await eventually("B's conversation header carrying \(expected.suffix)") {
            conversation.header.peerAvatar == expected.jpeg ? conversation.header : nil
        }
        XCTAssertEqual(header.avatarLabel, "Avery Proof, profile picture")
        let file = "b-header-\(expected.suffix).png"
        let image = try AvatarPicture.render(
            ConversationHeader(content: header, onBack: {}),
            width: 390,
            to: run.evidence.appendingPathComponent(file)
        )
        XCTAssertGreaterThan(AvatarPicture.count(expected.color, in: image), 500, "\(file): the picture is not drawn")
        XCTAssertEqual(AvatarPicture.count(expected.other, in: image), 0, "\(file): the other picture is still drawn")
    }

    private func avatarGets(_ run: Run) throws -> Int {
        try ObjectStoreRequest.read(run.config.objectLog)
            .filter { $0.method == "GET" && $0.key.hasPrefix("avatars/") }.count
    }
}
