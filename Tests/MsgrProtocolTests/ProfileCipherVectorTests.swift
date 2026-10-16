import CryptoKit
import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-2.9-IOS AC4: the cross-client profile cipher contract. Every vector in docs/profile-cipher.md seals to the
/// documented bytes under the fixed key and nonce, opens back, and agrees with an independent AES-GCM (CryptoKit, used
/// in this TEST only — the app's profile crypto is LibSignalClient's). A keyless or wrong-key peer cannot open it.
final class ProfileCipherVectorTests: XCTestCase {
    private struct Vector {
        let name: String
        let fields: [String: String]
    }

    private static let key = Data(repeating: 0x11, count: 32)
    private static let fixedNonce: ProfileCipher.NonceSource = { Data(repeating: 0x22, count: 12) }

    private static func vectors() throws -> [Vector] {
        let doc = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/profile-cipher.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        let section = try NSRegularExpression(pattern: #"### Vector: (\w+)\n\n((?:- .+\n?)+)"#)
        let line = try NSRegularExpression(pattern: #"- (.+?): `(.*)`"#)
        return section.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let name = Range(match.range(at: 1), in: text), let body = Range(match.range(at: 2), in: text)
            else { return nil }
            let block = String(text[body])
            var fields: [String: String] = [:]
            for item in line.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
                guard let key = Range(item.range(at: 1), in: block), let value = Range(item.range(at: 2), in: block)
                else { continue }
                fields[String(block[key])] = String(block[value])
            }
            return Vector(name: String(text[name]), fields: fields)
        }
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func bytes(hex: String) throws -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            try data.append(XCTUnwrap(UInt8(hex[index ..< next], radix: 16)))
            index = next
        }
        return data
    }

    func testEveryDocumentedVectorSealsOpensAndMatchesAnIndependentAESGCM() throws {
        let vectors = try Self.vectors()
        XCTAssertEqual(vectors.map(\.name), ["name", "about", "avatar"], "docs/profile-cipher.md lost a vector")
        for vector in vectors {
            let field = try XCTUnwrap(ProfileCipher.Field(rawValue: XCTUnwrap(vector.fields["field"])))
            let fieldKey = try ProfileCipher.fieldKey(field, profileKey: Self.key)
            XCTAssertEqual(Self.hex(fieldKey), vector.fields["field key (hex)"], vector.name)

            let sealed: Data
            let plaintext: Data
            if field == .avatar {
                plaintext = try Self.bytes(hex: XCTUnwrap(vector.fields["plaintext (hex)"]))
                sealed = try ProfileCipher.sealAvatar(plaintext, profileKey: Self.key, nonce: Self.fixedNonce)
                XCTAssertEqual(Self.hex(sealed), vector.fields["sealed (hex)"], vector.name)
                XCTAssertEqual(try ProfileCipher.openAvatar(sealed, profileKey: Self.key), plaintext)
            } else {
                let text = try XCTUnwrap(vector.fields["plaintext (UTF-8)"])
                let base64 = try ProfileCipher.sealText(
                    text,
                    field: field,
                    profileKey: Self.key,
                    nonce: Self.fixedNonce
                )
                XCTAssertEqual(base64, vector.fields["sealed (base64)"], vector.name)
                XCTAssertEqual(try ProfileCipher.openText(base64, field: field, profileKey: Self.key), text)
                sealed = try XCTUnwrap(Data(base64Encoded: base64))
                var padded = Data(text.utf8)
                padded.append(Data(count: (field == .name ? 128 : 512) - padded.count))
                plaintext = padded
            }

            // Independent check: CryptoKit opens the documented bytes with the documented field key.
            XCTAssertEqual(sealed.first, 0x01)
            let box = try AES.GCM.SealedBox(combined: sealed.dropFirst())
            XCTAssertEqual(try AES.GCM.open(box, using: SymmetricKey(data: fieldKey)), plaintext, vector.name)
        }
    }

    /// The cross-repo hand-off (`contracts/msgr-2-9-ios.yaml` → `profile-cipher-v1`) carries the same vectors as the
    /// doc, and they seal on iOS: the shared fixture can never drift from what this client produces.
    func testTheSharedContractFixtureCarriesExactlyTheDocumentedVectors() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("contracts/schemas/profile-cipher-v1.json")
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let shared = try XCTUnwrap(fixture["vectors"] as? [String: Any])
        XCTAssertEqual(shared["profileKeyHex"] as? String, Self.hex(Self.key))
        try XCTAssertEqual(shared["nonceHex"] as? String, Self.hex(Self.fixedNonce()))
        for vector in try Self.vectors() {
            let entry = try XCTUnwrap(shared[vector.name] as? [String: String], vector.name)
            XCTAssertEqual(entry["fieldKeyHex"], vector.fields["field key (hex)"], vector.name)
            if vector.name == "avatar" {
                XCTAssertEqual(entry["plaintextHex"], vector.fields["plaintext (hex)"])
                XCTAssertEqual(entry["sealedHex"], vector.fields["sealed (hex)"])
            } else {
                let text = try XCTUnwrap(entry["plaintext"], vector.name)
                XCTAssertEqual(text, vector.fields["plaintext (UTF-8)"], vector.name)
                let field = try XCTUnwrap(ProfileCipher.Field(rawValue: vector.name))
                let sealed = try ProfileCipher.sealText(
                    text,
                    field: field,
                    profileKey: Self.key,
                    nonce: Self.fixedNonce
                )
                XCTAssertEqual(entry["sealedBase64"], sealed, vector.name)
            }
        }
    }

    func testTextIsPaddedToItsBucketSoEveryNameSealsToTheSameLength() throws {
        let short = try ProfileCipher.sealText("A", field: .name, profileKey: Self.key)
        let long = try ProfileCipher.sealText(String(repeating: "é", count: 64), field: .name, profileKey: Self.key)
        XCTAssertEqual(Data(base64Encoded: short)?.count, 1 + 12 + 128 + 16)
        XCTAssertEqual(Data(base64Encoded: short)?.count, Data(base64Encoded: long)?.count)
        XCTAssertEqual(
            try Data(base64Encoded: ProfileCipher.sealText("", field: .about, profileKey: Self.key))?.count,
            1 + 12 + 512 + 16
        )
    }

    func testEachSealUsesAFreshNonce() throws {
        let first = try ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key)
        let second = try ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try ProfileCipher.openText(second, field: .name, profileKey: Self.key), "Mara")
    }

    func testAWrongKeyAnotherFieldOrATamperedByteCannotOpenIt() throws {
        let sealed = try ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key)
        let otherKey = Data(repeating: 0x33, count: 32)
        XCTAssertThrowsError(try ProfileCipher.openText(sealed, field: .name, profileKey: otherKey)) {
            XCTAssertEqual($0 as? ProfileCipherError, .decryptFailed)
        }
        XCTAssertThrowsError(try ProfileCipher.openText(sealed, field: .about, profileKey: Self.key))
        var bytes = try XCTUnwrap(Data(base64Encoded: sealed))
        bytes[20] ^= 0x01
        XCTAssertThrowsError(try ProfileCipher.openText(
            bytes.base64EncodedString(),
            field: .name,
            profileKey: Self.key
        ))
        bytes[20] ^= 0x01
        bytes[0] = 0x02
        XCTAssertThrowsError(try ProfileCipher.openText(
            bytes.base64EncodedString(),
            field: .name,
            profileKey: Self.key
        ))
        XCTAssertThrowsError(try ProfileCipher.openText("not base64!", field: .name, profileKey: Self.key))
        XCTAssertThrowsError(try ProfileCipher.openText("AQ==", field: .name, profileKey: Self.key), "too short")
    }

    func testOversizeOrNULTextAndAnOversizeAvatarAreRefusedNeverCut() {
        XCTAssertThrowsError(try ProfileCipher.sealText(
            String(repeating: "a", count: 129),
            field: .name,
            profileKey: Self.key
        )) {
            XCTAssertEqual($0 as? ProfileCipherError, .plaintextTooLong)
        }
        XCTAssertThrowsError(try ProfileCipher.sealText("a\u{0}b", field: .name, profileKey: Self.key))
        XCTAssertThrowsError(try ProfileCipher.sealAvatar(
            Data(count: ProfileCipher.maxAvatarCiphertext),
            profileKey: Self.key
        ))
        XCTAssertThrowsError(try ProfileCipher.sealText("Mara", field: .name, profileKey: Data(count: 31))) {
            XCTAssertEqual($0 as? ProfileCipherError, .invalidKey)
        }
    }
}
