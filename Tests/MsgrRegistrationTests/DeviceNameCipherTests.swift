import Foundation
import LibSignalClient
@testable import MsgrRegistration
import XCTest

final class DeviceNameCipherTests: XCTestCase {
    private let deviceName = "Jon's iPhone"

    func testRoundTripsUnderTheSameIdentity() throws {
        let pair = IdentityKeyPair.generate()
        let envelope = try DeviceNameCipher.encrypt(deviceName, identityKeyPair: pair)
        XCTAssertEqual(try DeviceNameCipher.decrypt(envelope, identityKeyPair: pair), deviceName)
    }

    func testEnvelopeIsVersionNonceCiphertextAndHidesThePlaintext() throws {
        let envelope = try DeviceNameCipher.encrypt(deviceName, identityKeyPair: .generate())
        let bytes = try XCTUnwrap(Data(base64Encoded: envelope))
        XCTAssertEqual(bytes.first, DeviceNameCipher.version)
        let expected = 1 + DeviceNameCipher.nonceLength + deviceName.utf8.count + 16
        XCTAssertEqual(bytes.count, expected, "version, nonce, ciphertext, tag")
        XCTAssertNil(bytes.range(of: Data(deviceName.utf8)))
        XCTAssertFalse(envelope.contains("iPhone"))
    }

    func testTwoEncryptionsDifferByNonce() throws {
        let pair = IdentityKeyPair.generate()
        let first = try DeviceNameCipher.encrypt(deviceName, identityKeyPair: pair)
        let second = try DeviceNameCipher.encrypt(deviceName, identityKeyPair: pair)
        XCTAssertNotEqual(first, second)
    }

    func testAnotherIdentityCannotDecrypt() throws {
        let envelope = try DeviceNameCipher.encrypt(deviceName, identityKeyPair: .generate())
        XCTAssertThrowsError(try DeviceNameCipher.decrypt(envelope, identityKeyPair: .generate())) { error in
            XCTAssertEqual(error as? DeviceNameCipher.Failure, .cryptoFailure)
        }
    }

    func testMalformedEnvelopesAreRefused() throws {
        let pair = IdentityKeyPair.generate()
        let valid = try XCTUnwrap(Data(base64Encoded: DeviceNameCipher.encrypt(deviceName, identityKeyPair: pair)))
        var wrongVersion = valid
        wrongVersion[0] = 2
        for envelope in ["not base64!", Data([1, 2, 3]).base64EncodedString(), wrongVersion.base64EncodedString()] {
            XCTAssertThrowsError(try DeviceNameCipher.decrypt(envelope, identityKeyPair: pair)) { error in
                XCTAssertEqual(error as? DeviceNameCipher.Failure, .malformedEnvelope, envelope)
            }
        }
    }
}
