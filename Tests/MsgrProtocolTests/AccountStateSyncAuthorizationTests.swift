import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1: foreign, revoked / ghost device and unauthorized inputs cannot affect account state. Every forged
/// change below is a REAL account-state document that the phone would apply from its own linked device; each is
/// refused through the production EnvelopeProcessor and the phone's account state is asserted unchanged after it.
final class AccountStateSyncAuthorizationTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// One forged change of every account-state kind, all naming state the phone holds.
    private static func forgeries(_ account: LinkedAccount) -> [ContentDocument] {
        let bob = account.bob.aci
        let target = ContentDocument.Target(timestamp: LinkedAccount.bobTimestamp, authorAci: bob)
        let future = Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000
        return [
            .sentSync(
                destinationAci: bob,
                timestamp: future,
                content: .reaction(timestamp: future, target: target, emoji: "💀", remove: false)
            ),
            .sentSync(
                destinationAci: bob,
                timestamp: future,
                content: .timerUpdate(timestamp: future, expireTimerSeconds: 5)
            ),
            .accountState(.readSync(timestamp: future, type: .read, authorAci: bob, timestamps: [target.timestamp])),
            .accountState(.deleteSync(timestamp: future, target: target)),
            .accountState(.blockSync(timestamp: future, peerAci: bob, blocked: true)),
            .accountState(.nicknameSync(timestamp: future, peerAci: bob, nickname: "Forged nickname")),
            .accountState(.folderSync(
                timestamp: future,
                folders: [SyncedFolder(
                    id: UUID().uuidString.lowercased(),
                    name: "Forged",
                    memberAcis: [bob],
                    memberGroupIds: []
                )]
            )),
            .accountState(.privacySync(
                timestamp: future,
                privacy: SyncedPrivacy(
                    readReceipts: false,
                    typingIndicators: false,
                    linkPreviews: true,
                    defaultTimerSeconds: 5
                )
            )),
        ]
    }

    private static func address(_ party: MessagingParty) throws -> ProtocolAddress {
        try ProtocolAddress(name: party.aci, deviceId: XCTUnwrap(UInt32(exactly: party.deviceId)))
    }

    func testASyncEnvelopeFromAForeignAciIsRefusedBeforeDecrypting() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let before = try AccountStateFixture.probe(account.phone, bob: account.bob.aci)
        let rowsBefore = try AccountStateFixture.stateRows(account.phone)
        let bobAddress = try Self.address(account.bob)
        for document in Self.forgeries(account) {
            let envelope = IncomingEnvelope(
                guid: UUID().uuidString.lowercased(),
                type: "sync",
                sourceAci: account.bob.aci,
                sourceDeviceId: 1,
                timestamp: 5,
                content: ContentPadding.pad(document.encoded())
            )
            do {
                _ = try await account.phone.processor.process(envelope)
                XCTFail("a foreign sync was accepted: \(document)")
            } catch {
                XCTAssertEqual(error, .unsupportedEnvelopeType)
            }
        }
        XCTAssertEqual(try AccountStateFixture.probe(account.phone, bob: account.bob.aci), before)
        XCTAssertEqual(try AccountStateFixture.stateRows(account.phone), rowsBefore)
        XCTAssertNil(try account.phone.party.store.identity(for: bobAddress, context: NullContext()))
    }

    func testAnAccountStateDocumentFromAnotherAccountIsOnlyAnUnsupportedRow() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let bob = account.bob
        try await MessagingFixture.connect(bob, to: account.phone, upload: MessagingFixture.publish(account.phone))
        let before = try AccountStateFixture.probe(account.phone, bob: bob.aci)
        for document in Self.forgeries(account) {
            try await bob.sender.submit(document, timestamp: 5, to: account.phone.aci)
            let outcome = try await account.phone.processor.process(MessagingFixture.lastEnvelope(
                from: bob,
                to: account.phone
            ))
            guard case .applied(.storedUnsupported) = outcome else { return XCTFail("\(document): \(outcome)") }
        }
        XCTAssertEqual(
            try AccountStateFixture.probe(account.phone, bob: bob.aci),
            before,
            "another account changed this account's state"
        )
    }

    func testTheOwnDevicesDocumentsOutsideASyncEnvelopeAreOnlyUnsupportedRows() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let before = try AccountStateFixture.probe(account.phone, bob: account.bob.aci)
        for document in Self.forgeries(account) {
            // The peer's real session, but a `prekey` / `ciphertext` envelope instead of `sync`.
            try await account.peer.sender.submit(document, timestamp: 5, to: account.phone.aci)
            let batch = try XCTUnwrap(account.peer.batches(to: account.phone.aci).last)
            XCTAssertNotEqual(batch.messages.first?.type, "sync")
            let outcome = try await account.phone.processor.process(
                MessagingFixture.envelope(batch, from: account.peer, toDevice: 1)
            )
            guard case .applied(.storedUnsupported) = outcome else { return XCTFail("\(document): \(outcome)") }
        }
        XCTAssertEqual(try AccountStateFixture.probe(account.phone, bob: account.bob.aci), before)
    }

    // swiftlint:disable:next function_body_length
    func testARevokedOrGhostDeviceUnderAnotherIdentityKeyChangesNothing() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        // The relay's ghost (or an unlinked, re-registered device): the phone's aci, NOT the phone's identity key.
        let ghost = try MessagingFixture.party("ghost", in: XCTUnwrap(directory), aci: phone.aci, deviceId: 3)
        let upload = try await MessagingFixture.publish(phone)
        let served = try MsgrAPI.PreKeyBundle(
            identityKey: upload.identityKey,
            devices: [MessagingFixture.device(upload, deviceId: 1, registrationId: phone.registrationId)]
        )
        for (_, bundle) in try WireBundle.bundles(from: served) {
            try processPreKeyBundle(
                bundle,
                for: Self.address(phone),
                ourAddress: Self.address(ghost),
                sessionStore: ghost.party.store,
                identityStore: ghost.party.store,
                now: Date(),
                context: NullContext()
            )
        }
        let before = try AccountStateFixture.probe(phone, bob: account.bob.aci)
        let rowsBefore = try AccountStateFixture.stateRows(phone)

        for document in Self.forgeries(account) {
            let ciphertext = try signalEncrypt(
                message: ContentPadding.pad(document.encoded()),
                for: Self.address(phone),
                localAddress: Self.address(ghost),
                sessionStore: ghost.party.store,
                identityStore: ghost.party.store,
                now: Date(),
                context: NullContext()
            )
            let envelope = IncomingEnvelope(
                guid: UUID().uuidString.lowercased(),
                type: "sync",
                sourceAci: phone.aci,
                sourceDeviceId: 3,
                timestamp: 5,
                content: ciphertext.serialize()
            )

            let outcome = try await phone.processor.process(envelope)

            XCTAssertEqual(outcome, .applied(.ignored), "\(document)")
            XCTAssertTrue(try phone.messages.isProcessed(guid: envelope.guid), "recorded, so the caller acks it")
        }
        XCTAssertEqual(
            try AccountStateFixture.probe(phone, bob: account.bob.aci),
            before,
            "a ghost changed account state"
        )
        XCTAssertEqual(try AccountStateFixture.stateRows(phone), rowsBefore)
        XCTAssertNil(
            try phone.party.store.identity(for: Self.address(ghost), context: NullContext()),
            "the ghost's identity was recorded"
        )
    }
}
