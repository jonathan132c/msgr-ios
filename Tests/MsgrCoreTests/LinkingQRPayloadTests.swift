import Foundation
import MsgrCore
import XCTest

/// The device-linking QR contract (MSGR-7.3-IOS, docs/provisioning.md): `msgr://link?address=…&key=…` with the new
/// device's 33-byte 0x05 public key as unpadded base64url; everything else is "That's not a msgr linking code".
final class LinkingQRPayloadTests: XCTestCase {
    /// The contract vector's new-device public key (private key = 32 bytes of 0x11).
    static let vectorKeyHex = "057b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13"

    static func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index ..< next], radix: 16) ?? 0)
            index = next
        }
        return data
    }

    private func assertRefused(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try LinkingQRPayload(text), file: file, line: line) { error in
            XCTAssertEqual(error as? LinkingQRPayloadError, LinkingQRPayloadError(), file: file, line: line)
            XCTAssertEqual("\(error)", "That's not a msgr linking code", file: file, line: line)
        }
    }

    // MARK: - The four AC cases

    func testParsesTheContractVectorsAddressAndKey() throws {
        let key = Self.bytes(Self.vectorKeyHex)
        let encoded = LinkingQRPayload.base64URLEncoded(key)
        XCTAssertFalse(encoded.contains("="), "the key must be unpadded")
        let text = "msgr://link?address=abc&key=\(encoded)"

        let payload = try LinkingQRPayload(text)

        XCTAssertEqual(payload.address, "abc")
        XCTAssertEqual(payload.publicKey, key)
        XCTAssertEqual(payload.publicKey.count, 33)
    }

    func testRefusesA32ByteKey() {
        let key = Self.bytes(Self.vectorKeyHex).dropFirst()
        XCTAssertEqual(key.count, 32)
        assertRefused("msgr://link?address=abc&key=\(LinkingQRPayload.base64URLEncoded(Data(key)))")
    }

    func testRefusesA33ByteKeyNotStartingWith0x05() {
        var key = Self.bytes(Self.vectorKeyHex)
        key[key.startIndex] = 0x08
        assertRefused("msgr://link?address=abc&key=\(LinkingQRPayload.base64URLEncoded(key))")
    }

    func testRefusesTheHTTPSScheme() {
        let key = LinkingQRPayload.base64URLEncoded(Self.bytes(Self.vectorKeyHex))
        assertRefused("https://link?address=abc&key=\(key)")
    }

    // MARK: - The rest of the contract

    func testRefusesAnotherHostAPathOrAMissingOrRepeatedParameter() {
        let key = LinkingQRPayload.base64URLEncoded(Self.bytes(Self.vectorKeyHex))
        assertRefused("msgr://pair?address=abc&key=\(key)")
        assertRefused("msgr://link/extra?address=abc&key=\(key)")
        assertRefused("msgr://link?key=\(key)")
        assertRefused("msgr://link?address=abc")
        assertRefused("msgr://link?address=&key=\(key)")
        assertRefused("msgr://link?address=abc&address=def&key=\(key)")
        assertRefused("msgr://link")
        assertRefused("")
        assertRefused("not a url at all")
    }

    func testRefusesPaddedOrStandardBase64Keys() {
        let key = Self.bytes(Self.vectorKeyHex)
        let encoded = LinkingQRPayload.base64URLEncoded(key)
        // 33 bytes is 44 characters with no padding; a padded or standard-alphabet key is not the contract's.
        assertRefused("msgr://link?address=abc&key=\(encoded)==")
        assertRefused("msgr://link?address=abc&key=\(encoded.dropLast())+")
        assertRefused("msgr://link?address=abc&key=\(encoded.dropLast())/")
        assertRefused("msgr://link?address=a/b&key=\(encoded)")
    }

    func testAcceptsCaseInsensitiveSchemeAndHostAndSurroundingWhitespace() throws {
        let key = Self.bytes(Self.vectorKeyHex)
        let encoded = LinkingQRPayload.base64URLEncoded(key)
        let payload = try LinkingQRPayload(" MSGR://Link?key=\(encoded)&address=x_Y-1\n")
        XCTAssertEqual(payload.address, "x_Y-1")
        XCTAssertEqual(payload.publicKey, key)
    }

    func testTextRoundTrips() throws {
        let key = Self.bytes(Self.vectorKeyHex)
        let payload = try LinkingQRPayload(LinkingQRPayload.text(address: "abc", publicKey: key))
        XCTAssertEqual(payload.address, "abc")
        XCTAssertEqual(payload.publicKey, key)
    }
}
