import Foundation
import GRDB
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1: the named state types, once per direction, shared by the online round trips and the
/// duplicate / replay / concurrent / offline matrix so every suite exercises the SAME inventory.
enum AccountStateRows {
    /// One change made through the phone's production mutation path.
    struct PhoneRow {
        let name: String
        let act: (LinkedAccount) async throws -> Void
    }

    /// One change the controlled peer sends the phone as a published document.
    struct PeerRow {
        let name: String
        let document: ContentDocument
        let timestamp: Int64
        /// An older change to the same state key, which must lose; nil for the forward-only kinds.
        let older: ContentDocument?
        let holds: (AccountStateFixture.Probe) -> Bool
    }

    /// The phone's rows, after seeding a message request from Carol on both devices (whose held delivery receipt
    /// Accept sends) and the publisher's first look; `baseline` is what that first look published (must be 0).
    struct PhoneInventory {
        let rows: [PhoneRow]
        let baseline: Int
    }

    // swiftlint:disable:next function_body_length
    static func phone(_ account: LinkedAccount, root: URL) async throws -> PhoneInventory {
        let phone = account.phone
        let carol = try MessagingFixture.party("carol", in: root)
        try await MessagingFixture.connect(phone, to: carol, upload: MessagingFixture.publish(carol))
        for device in [account.phone, account.peer] {
            try device.messages.apply(
                .text(timestamp: LinkedAccount.bobTimestamp + 5, body: "hi from carol", quote: nil),
                guid: UUID().uuidString, sourceAci: carol.aci, sourceDeviceId: 1, receivedAt: 2
            )
        }
        let carolChat = try XCTUnwrap(AccountStateFixture.query(phone) { db in
            try String.fetchOne(db, sql: "SELECT id FROM conversations WHERE recipient_aci = ?", arguments: [carol.aci])
        })
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        // The publisher's first look (at launch) stamps the current state without claiming it.
        let baseline = await publisher.publishPending()
        let requests = ConversationRequestActions(
            client: phone.server.client, messages: phone.messages, conversations: phone.conversations,
            sender: phone.sender
        )
        let preferences = PreferencesStore(database: phone.database)
        func outgoing(_ account: LinkedAccount, _ body: String) throws -> String {
            try AccountStateFixture.messageID(account.phone, body: body)
        }

        let rows: [PhoneRow] = [
            PhoneRow(name: "sent-message copies") { account in
                try await account.phone.sender.sendText(conversationID: account.phoneChat, body: "first")
                try await account.phone.sender.sendText(conversationID: account.phoneChat, body: "second")
            },
            PhoneRow(name: "delivered state") { _ in
                try await requests.accept(conversationID: carolChat)
            },
            PhoneRow(name: "read state") { account in
                try await ReadReceiptCoordinator(messages: account.phone.messages, sender: account.phone.sender)
                    .conversationViewed(conversationID: account.phoneChat)
            },
            PhoneRow(name: "reaction") { account in
                try await account.phone.sender.sendReaction(
                    conversationID: account.phoneChat, messageID: account.phoneIncoming, emoji: "👍", remove: false
                )
            },
            PhoneRow(name: "edit") { account in
                try await account.phone.sender.sendEdit(
                    conversationID: account.phoneChat, messageID: outgoing(account, "first"), body: "first, edited"
                )
            },
            PhoneRow(name: "pin") { account in
                try await account.phone.sender.sendPin(
                    conversationID: account.phoneChat, messageID: outgoing(account, "first, edited"), unpin: false
                )
            },
            PhoneRow(name: "disappearing timer set") { account in
                try await account.phone.sender.sendTimerUpdate(conversationID: account.phoneChat, seconds: 3600)
            },
            PhoneRow(name: "disappearing timer stop") { account in
                try await account.phone.sender.sendTimerUpdate(conversationID: account.phoneChat, seconds: 0)
            },
            PhoneRow(name: "account-scoped message deletion") { account in
                try account.phone.messages.deleteForMe(messageID: outgoing(account, "second"))
                await publisher.publishPending()
            },
            PhoneRow(name: "folder name / order / membership") { account in
                let work = try account.phone.conversations.createFolder(name: "Work")
                _ = try account.phone.conversations.createFolder(name: "Family")
                try account.phone.conversations.assign(conversationID: account.phoneChat, toFolder: work.id)
                let ids = try AccountStateFixture.query(account.phone) { db in
                    try String.fetchAll(db, sql: "SELECT id FROM folders ORDER BY position DESC")
                }
                try account.phone.conversations.reorderFolders(ids: ids)
                await publisher.publishPending()
            },
            PhoneRow(name: "privacy toggles") { _ in
                var changed = try preferences.read()
                changed.readReceipts = false
                changed.linkPreviews = false
                changed.defaultTimerSeconds = 86400
                try preferences.write(changed)
                await publisher.publishPending()
            },
            PhoneRow(name: "block") { account in try await requests.block(conversationID: account.phoneChat) },
            PhoneRow(name: "unblock") { account in try await requests.unblock(conversationID: account.phoneChat) },
        ]
        return PhoneInventory(rows: rows, baseline: baseline)
    }

    // swiftlint:disable function_body_length
    /// The peer's rows, after the phone sent two texts of its own ("mine one" / "mine two", the edit / pin / delete
    /// targets). Every change is newer than anything the phone did itself; each `older` is older than it.
    static func peer(_ account: LinkedAccount) async throws -> [PeerRow] {
        let phone = account.phone
        let bob = account.bob.aci
        let own = phone.aci
        try await phone.sender.sendText(conversationID: account.phoneChat, body: "mine one")
        try await phone.sender.sendText(conversationID: account.phoneChat, body: "mine two")
        let mine = try AccountStateFixture.query(phone) { db in
            try Int64.fetchAll(
                db, sql: "SELECT timestamp FROM messages WHERE direction = 'outgoing' ORDER BY timestamp"
            )
        }
        let (first, second) = (mine[0], mine[1])
        let base = Int64(Date().timeIntervalSince1970 * 1000) + 60000
        let bobMessage = ContentDocument.Target(timestamp: LinkedAccount.bobTimestamp, authorAci: bob)
        let ownFirst = ContentDocument.Target(timestamp: first, authorAci: own)
        let folder = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        func sent(_ timestamp: Int64, _ inner: ContentDocument) -> ContentDocument {
            .sentSync(destinationAci: bob, timestamp: timestamp, content: inner)
        }
        func state(_ value: ContentDocument.AccountState) -> ContentDocument {
            .accountState(value)
        }
        func privacy(_ on: Bool, previews: Bool, timer: Int) -> SyncedPrivacy {
            SyncedPrivacy(readReceipts: on, typingIndicators: on, linkPreviews: previews, defaultTimerSeconds: timer)
        }

        return [
            PeerRow(
                name: "sent-message copy",
                document: sent(base + 1, .text(timestamp: base + 1, body: "from desktop", quote: nil)),
                timestamp: base + 1, older: nil
            ) { $0.outgoingBodies.contains("\(base + 1):from desktop") },
            PeerRow(
                name: "delivered state",
                document: state(.readSync(
                    timestamp: base + 2, type: .delivery, authorAci: bob, timestamps: [bobMessage.timestamp]
                )),
                timestamp: base + 2, older: nil
            ) { $0.incomingStatuses == ["\(LinkedAccount.bobTimestamp):delivered"] },
            PeerRow(
                name: "read state",
                document: state(.readSync(
                    timestamp: base + 3, type: .read, authorAci: bob, timestamps: [bobMessage.timestamp]
                )),
                timestamp: base + 3, older: nil
            ) { $0.incomingStatuses == ["\(LinkedAccount.bobTimestamp):read"] && $0.unread == 0 },
            PeerRow(
                name: "reaction",
                document: sent(base + 4, .reaction(timestamp: base + 4, target: bobMessage, emoji: "🎉", remove: false)),
                timestamp: base + 4,
                older: sent(base - 4, .reaction(timestamp: base - 4, target: bobMessage, emoji: "👎", remove: false))
            ) { $0.ownReactions == ["\(LinkedAccount.bobTimestamp):🎉"] },
            PeerRow(
                name: "edit",
                document: sent(base + 5, .edit(timestamp: base + 5, targetTimestamp: first, body: "edited on desktop")),
                timestamp: base + 5,
                older: sent(base - 5, .edit(timestamp: base - 5, targetTimestamp: first, body: "stale edit"))
            ) { $0.outgoingBodies.contains("\(first):edited on desktop") },
            PeerRow(
                name: "pin",
                document: sent(base + 6, .pin(timestamp: base + 6, target: ownFirst, unpin: false)),
                timestamp: base + 6,
                older: sent(base - 6, .pin(timestamp: base - 6, target: ownFirst, unpin: true))
            ) { $0.pinned == 1 },
            PeerRow(
                name: "disappearing timer",
                document: sent(base + 7, .timerUpdate(timestamp: base + 7, expireTimerSeconds: 600)),
                timestamp: base + 7,
                older: sent(base - 7, .timerUpdate(timestamp: base - 7, expireTimerSeconds: 0))
            ) { $0.timer == 600 },
            PeerRow(
                name: "account-scoped message deletion",
                document: state(.deleteSync(
                    timestamp: base + 8, target: ContentDocument.Target(timestamp: second, authorAci: own)
                )),
                timestamp: base + 8, older: nil
            ) { !$0.outgoingBodies.contains("\(second):mine two") },
            PeerRow(
                name: "block",
                document: state(.blockSync(timestamp: base + 9, peerAci: bob, blocked: true)),
                timestamp: base + 9,
                older: state(.blockSync(timestamp: base - 9, peerAci: bob, blocked: false))
            ) { $0.blocked },
            PeerRow(
                name: "folders",
                document: state(.folderSync(
                    timestamp: base + 10,
                    folders: [SyncedFolder(id: folder, name: "Desk", memberAcis: [bob], memberGroupIds: [])]
                )),
                timestamp: base + 10,
                older: state(.folderSync(timestamp: base - 10, folders: []))
            ) { $0.folders == ["\(folder):Desk:0:\(bob)"] },
            PeerRow(
                name: "privacy toggles",
                document: state(
                    .privacySync(timestamp: base + 11, privacy: privacy(false, previews: true, timer: 300))
                ),
                timestamp: base + 11,
                older: state(.privacySync(timestamp: base - 11, privacy: privacy(true, previews: false, timer: 0)))
            ) { $0.privacy == [false, false, true] && $0.defaultTimer == 300 },
            PeerRow(
                name: "unblock",
                document: state(.blockSync(timestamp: base + 12, peerAci: bob, blocked: false)),
                timestamp: base + 12, older: nil
            ) { !$0.blocked },
        ]
    }
    // swiftlint:enable function_body_length
}
