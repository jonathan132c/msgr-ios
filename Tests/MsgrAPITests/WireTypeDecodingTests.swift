import Foundation
import MsgrAPI
import XCTest

final class WireTypeDecodingTests: XCTestCase {
    private let decoder = MsgrWire.makeDecoder()
    private let encoder = MsgrWire.makeEncoder()

    func testTimestampsDecodeAsMillisecondEpochInt64WithoutRounding() throws {
        let json = Data(#"""
        {"guid":"g1","type":"ciphertext","sourceAci":"A","sourceDeviceId":2,
         "timestamp":1700000000123,"content":"AQID"}
        """#.utf8)

        let envelope = try decoder.decode(IncomingEnvelope.self, from: json)

        XCTAssertEqual(envelope.timestamp, 1_700_000_000_123)
        XCTAssertEqual(envelope.content, Data([1, 2, 3]))
    }

    func testTimestampBeyondInt32RoundTrips() throws {
        let batch = OutgoingMessageBatch(
            timestamp: Int64(Int32.max) * 1000 + 7,
            messages: [.init(destinationDeviceId: 1, destinationRegistrationId: 42, type: "prekey", content: Data([9]))]
        )

        let decoded = try decoder.decode(OutgoingMessageBatch.self, from: encoder.encode(batch))

        XCTAssertEqual(decoded, batch)
    }

    func testBinaryFieldsEncodeAsBase64() throws {
        let key = PreKey(keyId: 7, publicKey: Data([0x05, 0xFF, 0x00]))

        let json = try XCTUnwrap(String(data: encoder.encode(key), encoding: .utf8))

        XCTAssertEqual(json, #"{"keyId":7,"publicKey":"Bf8A"}"#)
        XCTAssertEqual(try decoder.decode(PreKey.self, from: Data(json.utf8)), key)
    }

    func testPreKeyBundleDecodesWithAndWithoutAOneTimePreKey() throws {
        let json = Data(#"""
        {"identityKey":"BQ==","devices":[
          {"deviceId":1,"registrationId":11,"signedPreKey":{"keyId":1,"publicKey":"BQ==","signature":"AA=="},
           "preKey":{"keyId":2,"publicKey":"BQ=="},"pqPreKey":{"keyId":3,"publicKey":"CA==","signature":"AQ=="}},
          {"deviceId":2,"registrationId":12,"signedPreKey":{"keyId":4,"publicKey":"BQ==","signature":"AA=="},
           "pqPreKey":{"keyId":5,"publicKey":"CA==","signature":"AQ=="}}]}
        """#.utf8)

        let bundle = try decoder.decode(PreKeyBundle.self, from: json)

        XCTAssertEqual(bundle.identityKey, Data([5]))
        XCTAssertEqual(bundle.devices.map(\.deviceId), [1, 2])
        XCTAssertEqual(bundle.devices[0].preKey, PreKey(keyId: 2, publicKey: Data([5])))
        XCTAssertNil(bundle.devices[1].preKey)
        XCTAssertEqual(bundle.devices[1].pqPreKey.signature, Data([1]))
    }

    func testAbsentRegistrationLockIsOmittedNotNull() throws {
        let request = RegistrationRequest(
            sessionId: "s",
            identityKey: Data([5]),
            registrationId: 1234,
            device: .init(name: "iPhone", password: "pw")
        )

        let json = try XCTUnwrap(String(data: encoder.encode(request), encoding: .utf8))

        XCTAssertFalse(json.contains("registrationLock"), json)
        let locked = RegistrationRequest(
            sessionId: "s",
            identityKey: Data([5]),
            registrationId: 1234,
            device: .init(name: "iPhone", password: "pw"),
            registrationLock: .init(pin: "1234")
        )
        let lockedJSON = try XCTUnwrap(String(data: encoder.encode(locked), encoding: .utf8))
        XCTAssertTrue(lockedJSON.contains(#""registrationLock":{"pin":"1234"}"#), lockedJSON)
    }

    func testUsernameReserveRoundTrip() throws {
        let json = Data(#"{"username":"rowan.42","reservationToken":"t"}"#.utf8)

        let response = try decoder.decode(UsernameReserveResponse.self, from: json)

        XCTAssertEqual(response, UsernameReserveResponse(username: "rowan.42", reservationToken: "t"))
        XCTAssertEqual(
            try String(data: encoder.encode(UsernameReserveRequest(nickname: "rowan")), encoding: .utf8),
            #"{"nickname":"rowan"}"#
        )
    }
}
