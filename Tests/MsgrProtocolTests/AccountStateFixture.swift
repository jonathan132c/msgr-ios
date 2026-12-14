import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS: one account with two devices over real stores and real LibSignalClient sessions — the phone (device
/// 1, the primary) and a CONTROLLED linked peer (device 2: the phone's aci and identity, as provisioning gives it, its
/// own encrypted database and prekeys, standing in for MSGR-12.11-DESKTOP) — plus their contact Bob. Every byte
/// between the devices is the production `sync` batch: the phone's `submitSync` fan-out, the peer's `submit(…sync)`.
struct LinkedAccount {
    let phone: MessagingParty
    let peer: MessagingParty
    let bob: MessagingParty
    /// Each device's accepted chat with Bob.
    let phoneChat: String
    let peerChat: String
    /// Bob's text at `bobTimestamp`, held by both devices.
    let phoneIncoming: String
    let peerIncoming: String
    /// With `account(in:tap:)`'s tap: a third own device (3) the phone fans out to, which only the TEST reads — so a
    /// test can recover the exact document the phone's production path sent and have the phone send it again.
    var tap: MessagingParty?
    static let bobTimestamp: Int64 = 1_700_000_000_000
}

/// One `sync` envelope the phone sent device 2, with the plaintext document the tap read from the same batch.
struct PhoneEmission {
    let envelope: IncomingEnvelope
    let document: ContentDocument
}

enum AccountStateFixture {
    static let getDevices = "GET /v1/devices"

    static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    /// The account, both devices holding the same accepted chat with Bob and Bob's one text. With `tap`, the phone
    /// also fans out to a test-read device 3 (`LinkedAccount.tap`).
    static func account(
        in root: URL,
        tap withTap: Bool = false,
        ownAci: String = UUID().uuidString.lowercased(),
        bobAci: String = UUID().uuidString.lowercased(),
        peerOwnPuts: [RouteResponse] = [ProtocolFixture.accepted]
    ) async throws -> LinkedAccount {
        let phone = try MessagingFixture.party("phone", in: root, aci: ownAci)
        let peer = try MessagingFixture.party(
            "linked-peer",
            in: root,
            aci: phone.aci,
            deviceId: 2,
            identity: phone.party.identity
        )
        let bob = try MessagingFixture.party("bob", in: root, aci: bobAci)
        let bobUpload = try await MessagingFixture.publish(bob)
        try MessagingFixture.connect(phone, to: bob, upload: bobUpload)
        // MSGR-32.4-IOS: the peer is also a producer (the linked iPad), so it reaches Bob and the relay's block route.
        try MessagingFixture.connect(peer, to: bob, upload: bobUpload)
        for device in [phone, peer] {
            device.server.on("PUT /v1/accounts/blocks/\(bob.aci)", RouteResponse(status: 204))
            device.server.on("DELETE /v1/accounts/blocks/\(bob.aci)", RouteResponse(status: 204))
        }
        // The phone fans out to device 2 …
        let peerUpload = try await MessagingFixture.publish(peer)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(peerUpload, [
                MessagingFixture.device(peerUpload, deviceId: 2, registrationId: peer.registrationId),
            ])
        )
        let tap: MessagingParty? = try await withTap ? installTap(for: phone, in: root) : nil
        phone.server.on(getDevices, devices(withTap ? [1, 2, 3] : [1, 2]))
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)
        // … and the peer reaches the phone (device 1) of its own account.
        let phoneUpload = try await MessagingFixture.publish(phone)
        // `*` for `submit`'s whole-account fetch, `/1` for the iPad's own fan-out (`establishSessions` asks per
        // device).
        for path in ["*", "1"] {
            try peer.server.on(
                "GET /v1/keys/\(phone.aci)/\(path)",
                MessagingFixture.bundle(phoneUpload, [
                    MessagingFixture.device(phoneUpload, deviceId: 1, registrationId: phone.registrationId),
                ])
            )
        }
        for response in peerOwnPuts {
            peer.server.on(peer.putMessages(to: phone.aci), response)
        }
        let phoneChat = try phone.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let peerChat = try peer.conversations.openOrCreateDirectConversation(aci: bob.aci)
        return try LinkedAccount(
            phone: phone,
            peer: peer,
            bob: bob,
            phoneChat: phoneChat,
            peerChat: peerChat,
            phoneIncoming: receiveFromBob(phone, bob: bob),
            peerIncoming: receiveFromBob(peer, bob: bob),
            tap: tap
        )
    }

    /// The test-read own device 3 (`LinkedAccount.tap`), published so the phone's fan-out reaches it too.
    private static func installTap(for phone: MessagingParty, in root: URL) async throws -> MessagingParty {
        let device = try MessagingFixture.party(
            "tap", in: root, aci: phone.aci, deviceId: 3, identity: phone.party.identity
        )
        let tapUpload = try await MessagingFixture.publish(device)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/3",
            MessagingFixture.bundle(tapUpload, [
                MessagingFixture.device(tapUpload, deviceId: 3, registrationId: device.registrationId),
            ])
        )
        return device
    }

    /// Bob's one text, applied through the production apply (each device receives its own copy from the relay).
    private static func receiveFromBob(_ device: MessagingParty, bob: MessagingParty) throws -> String {
        let outcome = try device.messages.apply(
            .text(timestamp: LinkedAccount.bobTimestamp, body: "hello from bob", quote: nil),
            guid: UUID().uuidString.lowercased(),
            sourceAci: bob.aci,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(id, _) = outcome else {
            throw XCTSkip("unexpected seed outcome \(outcome)")
        }
        return id
    }

    /// The `sync` envelopes `act` makes the phone send to device 2 (one per own-aci batch it submitted).
    static func phoneEmits(
        _ account: LinkedAccount,
        _ act: () async throws -> Void
    ) async throws -> [IncomingEnvelope] {
        let before = try account.phone.batches(to: account.phone.aci).count
        try await act()
        return try account.phone.batches(to: account.phone.aci).dropFirst(before).map { batch in
            try MessagingFixture.envelope(batch, from: account.phone, toDevice: 2)
        }
    }

    /// The controlled peer sends `document` to the phone as its own account's `sync` envelope.
    static func peerSends(
        _ document: ContentDocument,
        timestamp: Int64,
        in account: LinkedAccount
    ) async throws -> IncomingEnvelope {
        try await account.peer.sender.submit(
            encoded: document.encoded(),
            timestamp: timestamp,
            to: account.phone.aci,
            envelopeType: EnvelopeProcessor.syncType
        )
        let batch = try XCTUnwrap(account.peer.batches(to: account.phone.aci).last)
        return try MessagingFixture.envelope(batch, from: account.peer, toDevice: 1)
    }

    /// Nickname ordering state, including removal tombstones, for authorization and convergence assertions.
    struct NicknameState: Equatable {
        let aci: String
        let nickname: String?
        let timestamp: Int64
    }

    /// Everything the account-state kinds can change on one device, read in one go; equal probes = converged.
    struct Probe: Equatable {
        let ownReactions: [String]
        let pinned: Int
        let timer: Int?
        let blocked: Bool
        let folders: [String]
        let privacy: [Bool]
        let defaultTimer: Int
        let outgoingBodies: [String]
        let incomingStatuses: [String]
        let unread: Int
        let nicknames: [NicknameState]
        let title: String?
    }

    static func probe(_ device: MessagingParty, bob: String) throws -> Probe {
        try device.database.queue.read { db in
            let chat = "SELECT id FROM conversations WHERE kind = 'direct' AND recipient_aci = '\(bob)'"
            let preferences = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT read_receipts, typing_indicators, link_previews, default_timer_seconds FROM preferences"
            ))
            return try Probe(
                ownReactions: String.fetchAll(
                    db,
                    sql: """
                    SELECT m.timestamp || ':' || r.emoji FROM reactions r JOIN messages m ON m.id = r.message_id
                    WHERE r.sender_aci = ? ORDER BY 1
                    """,
                    arguments: [device.aci]
                ),
                pinned: Int.fetchOne(db, sql: "SELECT count(*) FROM pins") ?? 0,
                timer: Int.fetchOne(db, sql: "SELECT timer_seconds FROM conversations WHERE id = (\(chat))"),
                blocked: Bool.fetchOne(db, sql: "SELECT blocked FROM conversations WHERE id = (\(chat))") ?? false,
                folders: String.fetchAll(
                    db,
                    sql: """
                    SELECT f.id || ':' || f.name || ':' || f.position || ':' || COALESCE(
                        (SELECT group_concat(c.recipient_aci) FROM conversations c WHERE c.folder = f.id), '')
                    FROM folders f ORDER BY f.position
                    """
                ),
                privacy: [preferences["read_receipts"], preferences["typing_indicators"], preferences["link_previews"]],
                defaultTimer: preferences["default_timer_seconds"],
                outgoingBodies: String.fetchAll(
                    db,
                    sql: """
                    SELECT timestamp || ':' || body FROM messages
                    WHERE direction = 'outgoing' AND kind = 'text' ORDER BY timestamp
                    """
                ),
                incomingStatuses: String.fetchAll(
                    db,
                    sql: """
                    SELECT timestamp || ':' || COALESCE(status, 'none') FROM messages
                    WHERE direction = 'incoming' AND kind = 'text' ORDER BY timestamp
                    """
                ),
                unread: Int.fetchOne(db, sql: "SELECT unread_count FROM conversations WHERE id = (\(chat))") ?? 0,
                nicknames: nicknameStates(db),
                title: String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = (\(chat))")
            )
        }
    }

    private static func nicknameStates(_ db: Database) throws -> [NicknameState] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT aci, nickname, nickname_updated_at FROM peer_profiles
            WHERE nickname_updated_at IS NOT NULL ORDER BY aci
            """
        ).map { row in
            NicknameState(aci: row["aci"], nickname: row["nickname"], timestamp: row["nickname_updated_at"])
        }
    }

    /// One synchronous read of `party`'s database (an async test would otherwise pick GRDB's async overload).
    static func query<T>(_ party: MessagingParty, _ body: (Database) throws -> T) throws -> T {
        try party.database.queue.read(body)
    }

    /// The id of `party`'s message with `body`.
    static func messageID(_ party: MessagingParty, body: String) throws -> String {
        try XCTUnwrap(query(party) { db in
            try String.fetchOne(db, sql: "SELECT id FROM messages WHERE body = ?", arguments: [body])
        })
    }

    /// Every account-state row a device's stores hold, for "nothing changed" assertions.
    static func stateRows(_ device: MessagingParty) throws -> Int {
        try device.database.queue.read { db in
            try Int.fetchOne(
                db,
                sql: """
                SELECT (SELECT count(*) FROM reactions) + (SELECT count(*) FROM pins)
                    + (SELECT count(*) FROM folders) + (SELECT count(*) FROM messages)
                    + (SELECT count(*) FROM conversations WHERE blocked = 1)
                    + (SELECT count(*) FROM conversations WHERE timer_seconds IS NOT NULL)
                    + (SELECT count(*) FROM account_state_versions WHERE timestamp > 0)
                """
            ) ?? 0
        }
    }
}
