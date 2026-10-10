import Foundation
import LibSignalClient
import MsgrAPI
import MsgrProtocol
import XCTest

/// AC5's machine check (docs/manual-tests.md, "MSGR-4.4-IOS — live prekey upload"): verifies a bundle a second device
/// fetched from a live msgr-server with `GET /v1/keys/{aci}/1`. Skipped unless `MSGR_LIVE_BUNDLE` names the saved JSON,
/// so `swift test` never needs a server.
final class LiveBundleVerificationTests: XCTestCase {
    func testTheLiveBundleSignaturesVerify() throws {
        guard let path = ProcessInfo.processInfo.environment["MSGR_LIVE_BUNDLE"], !path.isEmpty else {
            throw XCTSkip("set MSGR_LIVE_BUNDLE to a saved GET /v1/keys/{aci}/1 response to run this check")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let bundle = try MsgrWire.makeDecoder().decode(MsgrAPI.PreKeyBundle.self, from: data)
        XCTAssertEqual(bundle.identityKey.count, 33)
        let identity = try IdentityKey(bytes: bundle.identityKey).publicKey
        let device = try XCTUnwrap(bundle.devices.first, "the bundle names no device")

        XCTAssertEqual(device.signedPreKey.publicKey.count, 33)
        XCTAssertTrue(
            try identity.verifySignature(
                message: device.signedPreKey.publicKey,
                signature: device.signedPreKey.signature
            ),
            "signedPreKey.signature does not verify against identityKey over the 33-byte key"
        )
        XCTAssertNotNil(device.preKey, "the bundle carries no one-time EC prekey")
        XCTAssertEqual(device.pqPreKey.publicKey.count, KyberWireKey.wireLength)
        XCTAssertTrue(
            try identity.verifySignature(
                message: KyberWireKey.signedBytes(fromWire: device.pqPreKey.publicKey),
                signature: device.pqPreKey.signature
            ),
            "pqPreKey.signature does not verify against identityKey over 0x08 || key"
        )
        XCTAssertNoThrow(try KyberWireKey.kemPublicKey(fromWire: device.pqPreKey.publicKey))
    }
}
