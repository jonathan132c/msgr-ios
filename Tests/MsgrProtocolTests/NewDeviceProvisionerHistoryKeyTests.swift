import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-32.14-IOS: the link session's key kept for the phone's history decision. It is one-shot (the first `open` drops
/// it), memory-only and redacted, it opens ONLY a `msgr-history-transfer` envelope — never a provisioning one — and the
/// provisioning session is consumed exactly as before, so a replay is still refused. The plain `receive` still keeps no
/// key at all.
final class NewDeviceProvisionerHistoryKeyTests: XCTestCase {
    private static let address = "AAAAAAAAAAAAAAAAAAAAAA"
    private static let aci = "5f2a9c3e-0b1d-4e6f-8a7b-9c0d1e2f3a4b"
    private static let linkCode = String(repeating: "Lk_-", count: 10) + "abc"
    private static let binding = HistoryTransferEnvelope.Binding(aci: aci, deviceId: 2, linkCode: linkCode)

    private func provisioningEnvelope(to publicKey: Data) throws -> ProvisioningEnvelopeBody {
        let plain = ProvisioningEnvelope.Plaintext(
            aci: Self.aci, identityKeyPair: IdentityKeyPair.generate().serialize(), linkCode: Self.linkCode,
            profileKey: nil
        )
        return try ProvisioningEnvelope.seal(plain.encoded(), to: publicKey)
    }

    private func transfer() -> HistoryTransferEnvelope.Plaintext {
        HistoryTransferEnvelope.Plaintext(
            binding: Self.binding,
            archive: HistoryTransferEnvelope.Archive(
                archiveId: "a", archiveKey: Data(repeating: 0x44, count: 32), indexAttachmentId: "i",
                indexDigest: Data(repeating: 0x55, count: 32), expiresAt: 5
            )
        )
    }

    private func linked(
        _ provisioner: NewDeviceProvisioner = NewDeviceProvisioner()
    ) throws -> (ProvisioningCode, HistoryDecisionKey) {
        let code = provisioner.begin(address: Self.address)
        let (validated, key) = try provisioner.receiveRetainingHistoryKey(
            provisioningEnvelope(to: code.publicKey), at: Self.address
        )
        XCTAssertEqual(validated.aci, Self.aci)
        return (code, key)
    }

    func testTheRetainedKeyOpensTheDecisionSealedToTheLinkSessionKey() throws {
        let (code, key) = try linked()
        XCTAssertFalse(key.isDiscarded)
        let body = try HistoryTransferEnvelope.seal(transfer().encoded(), to: code.publicKey)

        XCTAssertEqual(key.open(body, expecting: Self.binding), transfer())
        XCTAssertTrue(key.isDiscarded, "the first open spends the key")
    }

    func testTheKeyIsOneShotEvenForARefusedFrame() throws {
        let (code, key) = try linked()
        let wrong = HistoryTransferEnvelope.Binding(aci: Self.aci, deviceId: 3, linkCode: Self.linkCode)
        let body = try HistoryTransferEnvelope.seal(transfer().encoded(), to: code.publicKey)

        XCTAssertNil(key.open(body, expecting: wrong), "another device id is refused")
        XCTAssertTrue(key.isDiscarded)
        XCTAssertNil(key.open(body, expecting: Self.binding), "a second frame opens nothing, even a valid one")
    }

    func testTheKeyNeverOpensAProvisioningEnvelope() throws {
        let (code, key) = try linked()
        let provisioning = try provisioningEnvelope(to: code.publicKey)

        XCTAssertNil(key.open(provisioning, expecting: Self.binding), "a different HKDF info: it cannot open")
        XCTAssertTrue(key.isDiscarded)
    }

    func testStartFreshAndATamperedBodyBehaveLikeTheEnvelopeOpener() throws {
        let (code, key) = try linked()
        let fresh = try HistoryTransferEnvelope.seal(
            HistoryTransferEnvelope.Plaintext(startFreshFor: Self.binding).encoded(), to: code.publicKey
        )
        XCTAssertEqual(key.open(fresh, expecting: Self.binding)?.decision, .startFresh)

        let (secondCode, secondKey) = try linked()
        let sealed = try HistoryTransferEnvelope.seal(transfer().encoded(), to: secondCode.publicKey)
        var flipped = sealed.ciphertext
        flipped[flipped.count - 1] ^= 0xFF
        let tampered = ProvisioningEnvelopeBody(
            ephemeralPublicKey: sealed.ephemeralPublicKey, nonce: sealed.nonce, ciphertext: flipped
        )
        XCTAssertNil(secondKey.open(tampered, expecting: Self.binding))
    }

    func testDiscardDropsTheKeyBeforeAnyDecision() throws {
        let (code, key) = try linked()
        key.discard()
        XCTAssertTrue(key.isDiscarded)
        let body = try HistoryTransferEnvelope.seal(transfer().encoded(), to: code.publicKey)
        XCTAssertNil(key.open(body, expecting: Self.binding))
    }

    /// The provisioning session is consumed exactly as the plain `receive` consumes it: a second delivery at the same
    /// address — with or without the key — is `.replayed`.
    func testProvisioningStillCannotBeReplayed() throws {
        let provisioner = NewDeviceProvisioner()
        let (code, _) = try linked(provisioner)
        let again = try provisioningEnvelope(to: code.publicKey)

        XCTAssertThrowsError(try provisioner.receive(again, at: Self.address)) {
            XCTAssertEqual($0 as? NewDeviceRefusal, .replayed)
        }
        XCTAssertThrowsError(try provisioner.receiveRetainingHistoryKey(again, at: Self.address)) {
            XCTAssertEqual($0 as? NewDeviceRefusal, .replayed)
        }
    }

    func testAPlainReceiveKeepsNoKeyAndARefusedOneHandsNoneOver() throws {
        let provisioner = NewDeviceProvisioner()
        let code = provisioner.begin(address: Self.address)
        XCTAssertThrowsError(
            try provisioner.receiveRetainingHistoryKey(
                provisioningEnvelope(to: PrivateKey.generate().publicKey.serialize()), at: Self.address
            )
        ) { XCTAssertEqual($0 as? NewDeviceRefusal, .undecryptable) }
        // The refusal consumed nothing: the genuine envelope still opens.
        XCTAssertNoThrow(try provisioner.receive(provisioningEnvelope(to: code.publicKey), at: Self.address))
    }

    func testTheKeyIsRedactedEverywhere() throws {
        let (_, key) = try linked()
        XCTAssertEqual(String(describing: key), "HistoryDecisionKey(<redacted>)")
        var dumped = ""
        dump(key, to: &dumped)
        XCTAssertFalse(dumped.contains("key"), "dump walks the empty mirror")
        XCTAssertEqual(Mirror(reflecting: key).children.count, 0)
    }
}
