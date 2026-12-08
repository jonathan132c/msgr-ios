import CryptoKit
import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-6.16-IOS: the group photo's key and blob are msgr-desktop's (docs/content-schema.md "Group state"). The vector
/// in Tests/Fixtures/group-avatar-vector-v1.json was written by desktop's PRODUCTION groups-codec.ts
/// (scripts/group-avatar-vector.mjs), so iOS opening it to the same bytes is the cross-client proof.
final class GroupAvatarCipherTests: XCTestCase {
    /// The committed cross-client vector.
    struct Vector {
        let groupKey: Data
        let attachmentId: String
        let nonce: Data
        let avatarKey: Data
        let jpeg: Data
        let jpegSha256: String
        let blob: Data
        let blobSha256: String
        let stateWithAvatar: Data
        let stateRemoved: Data

        static func load() throws -> Vector {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures/group-avatar-vector-v1.json")
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
            func hex(_ key: String) throws -> Data {
                try XCTUnwrap(Data(groupVectorHex: XCTUnwrap(root[key])), key)
            }
            func base64(_ key: String) throws -> Data {
                try XCTUnwrap(Data(base64Encoded: XCTUnwrap(root[key])), key)
            }
            return try Vector(
                groupKey: hex("groupKey"),
                attachmentId: XCTUnwrap(root["attachmentId"]),
                nonce: hex("nonce"),
                avatarKey: hex("avatarKey"),
                jpeg: base64("jpeg"),
                jpegSha256: XCTUnwrap(root["jpegSha256"]),
                blob: base64("blob"),
                blobSha256: XCTUnwrap(root["blobSha256"]),
                stateWithAvatar: base64("stateWithAvatar"),
                stateRemoved: base64("stateRemoved")
            )
        }
    }

    /// The values docs/content-schema.md prints: the fixture is the documented one.
    func testTheFixtureIsTheDocumentedVector() throws {
        let vector = try Vector.load()
        XCTAssertEqual(vector.groupKey, Data(repeating: 0x66, count: 32))
        XCTAssertEqual(vector.attachmentId, "6a3f0c2e-91b4-4d7a-8e15-2f9c0b7d4e61")
        XCTAssertEqual(vector.nonce, Data(repeating: 0x77, count: 12))
        let derived = "65a425f81006c2c23766a16072a7f8c06711d8bfee3a85918922cd941cccad70"
        XCTAssertEqual(vector.avatarKey.groupVectorHex, derived)
        XCTAssertEqual(Self.sha256(vector.jpeg), vector.jpegSha256)
        XCTAssertEqual(vector.jpegSha256, "d447bf7c5045e0bebd631f68bbc58b8343374c76da0c86cc8f3d10067be17e7a")
        XCTAssertEqual(Self.sha256(vector.blob), vector.blobSha256)
        XCTAssertEqual(vector.blobSha256, "40381bd0a11f8eb0ce5babf755884f350a918ebb42600896c61728ada3854809")
    }

    func testTheKeyIsDesktopsHKDF() throws {
        let vector = try Vector.load()
        XCTAssertEqual(
            try GroupAvatarCipher.avatarKey(groupKey: vector.groupKey, attachmentId: vector.attachmentId),
            vector.avatarKey
        )
    }

    /// AC1: the blob desktop sealed opens on iOS to exactly the JPEG desktop sealed.
    func testDesktopsBlobOpensToTheSameBytes() throws {
        let vector = try Vector.load()
        let opened = try GroupAvatarCipher.openAvatar(
            vector.blob,
            groupKey: vector.groupKey,
            attachmentId: vector.attachmentId
        )
        XCTAssertEqual(opened, vector.jpeg)
    }

    /// iOS seals exactly desktop's bytes for the same nonce, so a photo set from iOS later opens on desktop.
    func testSealingWithTheVectorsNonceIsByteIdentical() throws {
        let vector = try Vector.load()
        let sealed = try GroupAvatarCipher.sealAvatar(
            vector.jpeg,
            groupKey: vector.groupKey,
            attachmentId: vector.attachmentId,
            nonce: vector.nonce
        )
        XCTAssertEqual(sealed, vector.blob)
    }

    /// The state desktop sealed names the photo; the removal state omits the field (the canonical encoding).
    func testDesktopsStatesOpenWithAndWithoutThePhoto() throws {
        let vector = try Vector.load()
        let withPhoto = try GroupStateCipher.open(vector.stateWithAvatar, key: vector.groupKey)
        XCTAssertEqual(withPhoto.avatarAttachmentId, vector.attachmentId)
        XCTAssertEqual(withPhoto.name, "Tenants Union")
        XCTAssertNil(try GroupStateCipher.open(vector.stateRemoved, key: vector.groupKey).avatarAttachmentId)
    }

    func testAnAlteredTruncatedOrMisaddressedBlobIsRefused() throws {
        let vector = try Vector.load()
        var flipped = vector.blob
        flipped[flipped.index(flipped.startIndex, offsetBy: 40)] ^= 0x01
        let key = vector.groupKey
        let id = vector.attachmentId
        for blob in [flipped, vector.blob.prefix(vector.blob.count - 1), vector.blob.prefix(8)] {
            XCTAssertThrowsError(try GroupAvatarCipher.openAvatar(Data(blob), groupKey: key, attachmentId: id))
        }
        let otherID = "0b3f0c2e-91b4-4d7a-8e15-2f9c0b7d4e61"
        XCTAssertThrowsError(try GroupAvatarCipher.openAvatar(vector.blob, groupKey: key, attachmentId: otherID))
        let otherKey = Data(repeating: 0x67, count: 32)
        XCTAssertThrowsError(try GroupAvatarCipher.openAvatar(vector.blob, groupKey: otherKey, attachmentId: id))
    }

    /// Desktop refuses a key that is not 32 bytes and an id that is not a lowercase UUID; so does iOS.
    func testAMalformedKeyOrIdIsRefused() throws {
        let vector = try Vector.load()
        let upper = vector.attachmentId.uppercased()
        XCTAssertThrowsError(try GroupAvatarCipher.avatarKey(groupKey: vector.groupKey, attachmentId: upper))
        XCTAssertThrowsError(try GroupAvatarCipher.avatarKey(groupKey: vector.groupKey, attachmentId: "a/1"))
        let short = Data(count: 16)
        XCTAssertThrowsError(try GroupAvatarCipher.avatarKey(groupKey: short, attachmentId: vector.attachmentId))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension Data {
    /// `hex` (lowercase or uppercase pairs) as bytes, or nil (shared with GroupManagerAvatarTests).
    init?(groupVectorHex hex: String) {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index ..< next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    var groupVectorHex: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
