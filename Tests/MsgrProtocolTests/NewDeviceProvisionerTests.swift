import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-32.2-IOS AC2: the new device's opener beside `ProvisioningEnvelope`. The contract's published vector
/// (docs/provisioning.md: new-device key 32 × 0x11, phone ephemeral 32 × 0x22, nonce 12 × 0x33) decrypts to its
/// plaintext; bytes sealed by the production `ProvisioningEnvelope.seal` open and validate; and a tampered tag, a key
/// that is not 33 bytes or does not start with 0x05, an expired address and a replayed envelope are each refused with
/// nothing delivered.
final class NewDeviceProvisionerTests: XCTestCase {
    private enum Vector {
        static let privateKey = Data(repeating: 0x11, count: 32)
        static let ephemeralPublic = "050faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20"
        static let nonce = Data(repeating: 0x33, count: 12)
        static let plaintext = #"{"v":1,"aci":"00000000-0000-4000-8000-000000000001","#
            + #""identityKeyPair":"AA==","linkCode":"L"}"#
        static let sealed = "TFiOLI2U4YlKXN4bv5rD44oJNdIdDlk0KtplAE8iwJRkWVOBPjbNojHw2P5B0mQz"
            + "pj9rno9k6oFDps+R61t7qMOpP4mdcqgzbFmviXkIkzO+FS9+isNvb2WpL7BE5ytwQsUBCkULV7Xl3r87"

        static var body: ProvisioningEnvelopeBody {
            ProvisioningEnvelopeBody(
                ephemeralPublicKey: bytes(ephemeralPublic),
                nonce: nonce,
                ciphertext: Data(base64Encoded: sealed) ?? Data()
            )
        }
    }

    private static let addressA = "AAAAAAAAAAAAAAAAAAAAAA"
    private static let addressB = "BBBBBBBBBBBBBBBBBBBBBB"
    private static let aci = "5F2A9C3E-0B1D-4E6F-8A7B-9C0D1E2F3A4B"
    private static let linkCode = String(repeating: "Lk_-", count: 10) + "abc"

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_800_000_000)

        var now: Date {
            lock.withLock { current }
        }

        func advance(_ seconds: TimeInterval) {
            lock.withLock { current = current.addingTimeInterval(seconds) }
        }
    }

    private static func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index ..< next], radix: 16) ?? 0)
            index = next
        }
        return data
    }

    private func provisioner(clock: Clock = Clock(), key: Data? = nil) -> NewDeviceProvisioner {
        NewDeviceProvisioner(now: { clock.now }, makeKey: {
            guard let key, let fixed = try? PrivateKey(key) else { return PrivateKey.generate() }
            return fixed
        })
    }

    private func plaintext(profileKey: Data? = Data(repeating: 0x5A, count: 32)) -> (Data, Data) {
        let identity = IdentityKeyPair.generate().serialize()
        let plain = ProvisioningEnvelope.Plaintext(
            aci: Self.aci.lowercased(), identityKeyPair: identity, linkCode: Self.linkCode, profileKey: profileKey
        )
        return (plain.encoded(), identity)
    }

    private func assertRefused(
        _ provisioner: NewDeviceProvisioner,
        _ body: ProvisioningEnvelopeBody,
        at address: String,
        as refusal: NewDeviceRefusal,
        line: UInt = #line
    ) {
        do {
            let delivered = try provisioner.receive(body, at: address)
            XCTFail("delivered \(delivered) instead of refusing as \(refusal)", line: line)
        } catch {
            XCTAssertEqual(error, refusal, line: line)
        }
    }

    // MARK: - The published vector

    func testTheContractVectorDecryptsToItsPlaintext() throws {
        let key = try PrivateKey(Vector.privateKey)
        XCTAssertEqual(try ProvisioningEnvelope.decrypt(Vector.body, with: key), Data(Vector.plaintext.utf8))
        let code = provisioner(key: Vector.privateKey).begin(address: Self.addressA)
        XCTAssertEqual(code.publicKey, Self.bytes("057b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13"))
        XCTAssertEqual(try LinkingQRPayload(code.qrText).publicKey, code.publicKey, "the phone parses the QR back")
        XCTAssertEqual(try LinkingQRPayload(code.qrText).address, Self.addressA)
    }

    /// The vector's `AA==` identity and one-character code are not real material: it opens, then validation refuses.
    func testTheVectorOpensButIsRefusedAtValidation() {
        let provisioner = provisioner(key: Vector.privateKey)
        provisioner.begin(address: Self.addressA)
        assertRefused(provisioner, Vector.body, at: Self.addressA, as: .invalidPlaintext)
    }

    // MARK: - Production-sealed bytes

    func testBytesSealedByTheProductionEnvelopeOpenAndValidate() throws {
        let provisioner = provisioner()
        let code = provisioner.begin(address: Self.addressA)
        let (plain, identity) = plaintext()

        let body = try ProvisioningEnvelope.seal(plain, to: code.publicKey)
        let delivered = try provisioner.receive(body, at: Self.addressA)

        XCTAssertEqual(delivered.aci, Self.aci.lowercased())
        XCTAssertEqual(delivered.identityKeyPair, identity)
        XCTAssertEqual(delivered.linkCode, Self.linkCode)
        XCTAssertEqual(delivered.profileKey, Data(repeating: 0x5A, count: 32))
        XCTAssertEqual(String(describing: delivered), "ValidatedProvisioning(<redacted>)")
    }

    /// MSGR-11.239-IOS: `dump` (and `po`) walk the mirror, not `description`, so a plain struct printed the aci, the
    /// link code and both keys. The validated plaintext has no children and one redacted reflection.
    func testValidatedProvisioningNeverDumpsItsSecrets() throws {
        let provisioner = provisioner()
        let code = provisioner.begin(address: Self.addressA)
        let (plain, identity) = plaintext()
        let body = try ProvisioningEnvelope.seal(plain, to: code.publicKey)
        let delivered = try provisioner.receive(body, at: Self.addressA)

        var dumped = ""
        dump(delivered, to: &dumped)
        for secret in [
            Self.aci.lowercased(), Self.linkCode, identity.base64EncodedString(),
            Data(repeating: 0x5A, count: 32).base64EncodedString(),
        ] {
            XCTAssertFalse(dumped.contains(secret), "the dump printed a secret")
        }
        XCTAssertTrue(Mirror(reflecting: delivered).children.isEmpty)
        XCTAssertEqual(String(reflecting: delivered), "ValidatedProvisioning(<redacted>)")
    }

    func testAPlaintextWithoutAProfileKeyDeliversNone() throws {
        let provisioner = provisioner()
        let code = provisioner.begin(address: Self.addressA)
        let body = try ProvisioningEnvelope.seal(plaintext(profileKey: nil).0, to: code.publicKey)
        XCTAssertNil(try provisioner.receive(body, at: Self.addressA).profileKey)
    }

    // MARK: - Refusals, nothing delivered

    func testATamperedTagIsUndecryptable() throws {
        let provisioner = provisioner()
        let code = provisioner.begin(address: Self.addressA)
        let sealed = try ProvisioningEnvelope.seal(plaintext().0, to: code.publicKey)
        var ciphertext = sealed.ciphertext
        ciphertext[ciphertext.index(before: ciphertext.endIndex)] ^= 0x01
        let tampered = ProvisioningEnvelopeBody(
            ephemeralPublicKey: sealed.ephemeralPublicKey, nonce: sealed.nonce, ciphertext: ciphertext
        )
        assertRefused(provisioner, tampered, at: Self.addressA, as: .undecryptable)
        XCTAssertNotNil(try? provisioner.receive(sealed, at: Self.addressA), "a refusal does not burn the session")
    }

    func testAKeyThatIsNot33BytesIsRefused() throws {
        let provisioner = provisioner()
        let code = provisioner.begin(address: Self.addressA)
        let sealed = try ProvisioningEnvelope.seal(plaintext().0, to: code.publicKey)
        let short = ProvisioningEnvelopeBody(
            ephemeralPublicKey: sealed.ephemeralPublicKey.dropFirst(),
            nonce: sealed.nonce,
            ciphertext: sealed.ciphertext
        )
        assertRefused(provisioner, short, at: Self.addressA, as: .invalidEphemeralKey)
    }

    /// Checked BEFORE libsignal parses the key: a 0x06 type byte is a key-shape refusal, not a decrypt failure.
    func testAKeyThatDoesNotStartWith0x05IsRefused() throws {
        let provisioner = provisioner()
        let code = provisioner.begin(address: Self.addressA)
        let sealed = try ProvisioningEnvelope.seal(plaintext().0, to: code.publicKey)
        var key = sealed.ephemeralPublicKey
        key[key.startIndex] = 0x06
        let wrongType = ProvisioningEnvelopeBody(
            ephemeralPublicKey: key, nonce: sealed.nonce, ciphertext: sealed.ciphertext
        )
        assertRefused(provisioner, wrongType, at: Self.addressA, as: .invalidEphemeralKey)
        XCTAssertThrowsError(try ProvisioningEnvelope.decrypt(wrongType, with: PrivateKey.generate())) { error in
            XCTAssertEqual(error as? ProvisioningOpenFailure, .invalidEphemeralKey)
        }
    }

    /// The session's lifetime is the server's 10 minutes: at 599 s it still opens, at 600 s it is expired.
    func testAnExpiredAddressIsRefused() throws {
        let clock = Clock()
        let provisioner = provisioner(clock: clock)
        let code = provisioner.begin(address: Self.addressA)
        let body = try ProvisioningEnvelope.seal(plaintext().0, to: code.publicKey)

        clock.advance(600)
        assertRefused(provisioner, body, at: Self.addressA, as: .expired)

        let fresh = self.provisioner(clock: clock)
        let freshCode = fresh.begin(address: Self.addressA)
        clock.advance(599)
        XCTAssertNoThrow(try fresh.receive(
            ProvisioningEnvelope.seal(plaintext().0, to: freshCode.publicKey),
            at: Self.addressA
        ))
    }

    func testAReplayedEnvelopeIsRefusedAfterTheFirstDelivery() throws {
        let provisioner = provisioner()
        let code = provisioner.begin(address: Self.addressA)
        let body = try ProvisioningEnvelope.seal(plaintext().0, to: code.publicKey)

        XCTAssertNoThrow(try provisioner.receive(body, at: Self.addressA))
        assertRefused(provisioner, body, at: Self.addressA, as: .replayed)
    }

    /// Show a new code: the old address is unknown, and an envelope sealed for the old key cannot open at the new one.
    func testANewCodeRefusesTheOldAddressAndTheOldKey() throws {
        let provisioner = provisioner()
        let old = provisioner.begin(address: Self.addressA)
        let forOld = try ProvisioningEnvelope.seal(plaintext().0, to: old.publicKey)

        let renewed = provisioner.renew(address: Self.addressB)

        XCTAssertNotEqual(renewed.publicKey, old.publicKey)
        XCTAssertNotEqual(renewed.address, old.address)
        assertRefused(provisioner, forOld, at: Self.addressA, as: .unknownAddress)
        assertRefused(provisioner, forOld, at: Self.addressB, as: .undecryptable)
        provisioner.discard()
        assertRefused(provisioner, forOld, at: Self.addressB, as: .unknownAddress)
    }

    // MARK: - The plaintext validator

    func testOffContractPlaintextsAreRefused() {
        let identity = IdentityKeyPair.generate().serialize().base64EncodedString()
        let aci = Self.aci.lowercased()
        let valid = #"{"v":1,"aci":"\#(aci)","identityKeyPair":"\#(identity)","linkCode":"\#(Self.linkCode)""#
        XCTAssertNotNil(ProvisioningPlaintextValidator.validate(Data((valid + "}").utf8)), "the control case")
        for (label, json) in [
            ("an extra key", valid + #","deviceCredential":"x"}"#),
            ("a phone number", valid + #","number":"+15550101234"}"#),
            ("a null profile key", valid + #","profileKey":null}"#),
            ("a 31-byte profile key", valid + #","profileKey":"\#(Data(count: 31).base64EncodedString())"}"#),
            ("v 2", valid.replacingOccurrences(of: #""v":1"#, with: #""v":2"#) + "}"),
            ("v true", valid.replacingOccurrences(of: #""v":1"#, with: #""v":true"#) + "}"),
            ("no link code", #"{"v":1,"aci":"\#(aci)","identityKeyPair":"\#(identity)"}"#),
            ("a short link code", valid.replacingOccurrences(of: Self.linkCode, with: "abc") + "}"),
            ("a non-uuid aci", valid.replacingOccurrences(of: aci, with: "not-an-aci") + "}"),
            ("an identity that is not a key pair", valid.replacingOccurrences(of: identity, with: "AA==") + "}"),
            ("a non-canonical identity", valid.replacingOccurrences(of: identity, with: "AB==") + "}"),
            ("a top-level array", "[" + valid + "}]"),
        ] {
            XCTAssertNil(ProvisioningPlaintextValidator.validate(Data(json.utf8)), label)
        }
    }
}
