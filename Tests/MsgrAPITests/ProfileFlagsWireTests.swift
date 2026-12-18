import Foundation
import MsgrAPI
import XCTest

/// MSGR-33.7-IOS: `flagsCiphertext` on the wire. A nil value must leave the KEY out of `PUT /v1/profile` (a `null`
/// could read as "clear it" to the relay), and a response with or without the field decodes.
final class ProfileFlagsWireTests: XCTestCase {
    private func object(_ request: ProfileWriteRequest) throws -> [String: Any] {
        let data = try MsgrWire.makeEncoder().encode(request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testANilFlagsCiphertextEncodesWithNoKeyAtAll() throws {
        let body = try object(ProfileWriteRequest(
            nameCiphertext: "bg==",
            aboutCiphertext: "YQ==",
            avatarKey: nil,
            flagsCiphertext: nil
        ))
        XCTAssertEqual(Set(body.keys), ["nameCiphertext", "aboutCiphertext"])
        XCTAssertNil(body["flagsCiphertext"])
        XCTAssertFalse(body.keys.contains("flagsCiphertext"), "absent, not null")
    }

    func testASetFlagsCiphertextIsSentVerbatim() throws {
        let body = try object(ProfileWriteRequest(
            nameCiphertext: "bg==",
            aboutCiphertext: "YQ==",
            avatarKey: "k",
            flagsCiphertext: "ASIi/+=="
        ))
        XCTAssertEqual(body["flagsCiphertext"] as? String, "ASIi/+==")
    }

    func testAResponseDecodesWithAndWithoutTheFlagsField() throws {
        let base = #""nameCiphertext":"bg==","aboutCiphertext":"YQ==","identityKey":"BQ==","updatedAt":"v1""#
        let decoder = MsgrWire.makeDecoder()
        let without = try decoder.decode(ProfileResponse.self, from: Data("{\(base)}".utf8))
        XCTAssertNil(without.flagsCiphertext)
        let with = try decoder.decode(
            ProfileResponse.self,
            from: Data("{\(base),\"flagsCiphertext\":\"ASIi\"}".utf8)
        )
        XCTAssertEqual(with.flagsCiphertext, "ASIi")
    }
}
