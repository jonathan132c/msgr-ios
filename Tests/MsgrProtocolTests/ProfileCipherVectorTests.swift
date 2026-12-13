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

    private static let trueLiteral = #"{"screenshotsAllowed":true}"#
    private static let falseLiteral = #"{"screenshotsAllowed":false}"#

    /// The padding bucket spelled out independently of `ProfileCipher`'s own constants.
    private static func bucket(_ field: ProfileCipher.Field) -> Int {
        switch field {
        case .name: 128
        case .about: 512
        case .flags: 32
        case .avatar: 0
        }
    }

    /// Seals one documented text-shaped vector (name, about or a flags literal) with the production path.
    private static func seal(_ text: String, field: ProfileCipher.Field) throws -> String {
        guard field == .flags else {
            return try ProfileCipher.sealText(text, field: field, profileKey: key, nonce: fixedNonce)
        }
        XCTAssertTrue([trueLiteral, falseLiteral].contains(text), "a flags vector is one of the two literals")
        return try ProfileCipher.sealFlags(screenshotsAllowed: text == trueLiteral, profileKey: key, nonce: fixedNonce)
    }

    func testEveryDocumentedVectorSealsOpensAndMatchesAnIndependentAESGCM() throws {
        let vectors = try Self.vectors()
        XCTAssertEqual(
            vectors.map(\.name),
            ["name", "about", "avatar", "flagsTrue", "flagsFalse"],
            "docs/profile-cipher.md lost a vector"
        )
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
                let base64 = try Self.seal(text, field: field)
                XCTAssertEqual(base64, vector.fields["sealed (base64)"], vector.name)
                if field == .flags {
                    XCTAssertEqual(
                        ProfileCipher.openFlags(base64, profileKey: Self.key),
                        text == Self.trueLiteral,
                        vector.name
                    )
                } else {
                    XCTAssertEqual(try ProfileCipher.openText(base64, field: field, profileKey: Self.key), text)
                }
                sealed = try XCTUnwrap(Data(base64Encoded: base64))
                var padded = Data(text.utf8)
                padded.append(Data(count: Self.bucket(field) - padded.count))
                plaintext = padded
            }
            if field == .flags {
                XCTAssertEqual(sealed.count, 61, "\(vector.name): 1 + 12 + 32 + 16")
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
                let field = try XCTUnwrap(ProfileCipher.Field(rawValue: XCTUnwrap(vector.fields["field"])))
                XCTAssertEqual(entry["sealedBase64"], try Self.seal(text, field: field), vector.name)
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

    /// An authentic seal under the flags key of `plaintext`: only the plaintext differs from a real flags value.
    private func authenticFlagsSeal(_ plaintext: Data) throws -> Data {
        let fieldKey = try ProfileCipher.fieldKey(.flags, profileKey: Self.key)
        let nonce = try AES.GCM.Nonce(data: Self.fixedNonce())
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: fieldKey), nonce: nonce)
        return try Data([0x01]) + XCTUnwrap(box.combined)
    }

    private func padded(_ text: String, to size: Int) -> Data {
        var data = Data(text.utf8)
        data.append(Data(count: size - data.count))
        return data
    }

    /// MSGR-33.7-IOS AC1: a tampered or malformed flags ciphertext opens to NO flag (nil), never to true and never to
    /// a guessed false. Two boundaries: a seal that does not authenticate (decrypt) and an authentic seal whose
    /// plaintext is not one of the two canonical literals (decode).
    func testATamperedOrMalformedFlagsCiphertextOpensToNoFlag() throws {
        let genuine = try ProfileCipher.sealFlags(screenshotsAllowed: true, profileKey: Self.key)
        XCTAssertEqual(ProfileCipher.openFlags(genuine, profileKey: Self.key), true, "the control opens")
        let bytes = try XCTUnwrap(Data(base64Encoded: genuine))
        func mutated(_ change: (inout Data) -> Void) -> String {
            var copy = bytes
            change(&copy)
            return copy.base64EncodedString()
        }

        // Decrypt boundary.
        let nameCiphertext = try ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key)
        let broken: [String: String] = [
            "flipped tag byte": mutated { $0[$0.count - 1] ^= 0x01 },
            "flipped ciphertext byte": mutated { $0[20] ^= 0x01 },
            "flipped nonce byte": mutated { $0[1] ^= 0x01 },
            "version 0x02": mutated { $0[0] = 0x02 },
            "truncated to 60 bytes": mutated { $0.removeLast() },
            "not base64": "not base64!",
            "empty": "",
            "a name ciphertext offered as flags": nameCiphertext,
        ]
        for (label, sealed) in broken {
            XCTAssertNil(ProfileCipher.openFlags(sealed, profileKey: Self.key), label)
        }
        XCTAssertNil(ProfileCipher.openFlags(genuine, profileKey: Data(repeating: 0x33, count: 32)), "wrong key")
        XCTAssertNil(ProfileCipher.openFlags(genuine, profileKey: Data(count: 31)), "invalid key")

        // Decode boundary: authentic, but not canonical.
        let noncanonical: [String: Data] = [
            "number instead of a boolean": padded(#"{"screenshotsAllowed":1}"#, to: 32),
            "a string instead of a boolean": padded(#"{"screenshotsAllowed":"true"}"#, to: 32),
            "another key": padded(#"{"screenshotsBlocked":true}"#, to: 32),
            "whitespace": padded(#"{"screenshotsAllowed": true}"#, to: 32),
            "non-zero padding": Data(Self.trueLiteral.utf8) + Data(repeating: 0x01, count: 5),
            "a 31-byte plaintext": padded(Self.trueLiteral, to: 31),
            "a 33-byte plaintext": padded(Self.trueLiteral, to: 33),
        ]
        for (label, plaintext) in noncanonical {
            let sealed = try authenticFlagsSeal(plaintext).base64EncodedString()
            XCTAssertNil(ProfileCipher.openFlags(sealed, profileKey: Self.key), label)
        }
        // The control for the decode boundary: the same helper with a canonical plaintext opens.
        let canonical = try authenticFlagsSeal(padded(Self.falseLiteral, to: 32)).base64EncodedString()
        XCTAssertEqual(ProfileCipher.openFlags(canonical, profileKey: Self.key), false)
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
        // Free text never reaches the flags or avatar fields: the flags only seal the two canonical literals.
        XCTAssertThrowsError(try ProfileCipher.sealText(Self.trueLiteral, field: .flags, profileKey: Self.key))
        XCTAssertThrowsError(try ProfileCipher.sealText("x", field: .avatar, profileKey: Self.key))
        XCTAssertThrowsError(try ProfileCipher.sealAvatar(
            Data(count: ProfileCipher.maxAvatarCiphertext),
            profileKey: Self.key
        ))
        XCTAssertThrowsError(try ProfileCipher.sealText("Mara", field: .name, profileKey: Data(count: 31))) {
            XCTAssertEqual($0 as? ProfileCipherError, .invalidKey)
        }
    }
}
