import CryptoKit
import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

private struct BackupPaidMediaVector: Decodable {
    let attachmentId: String
    let mediaKeyHex: String
}

final class BackupPaidMediaTests: XCTestCase {
    private struct Vectors: Decodable {
        let archiveKeyHex: String
        let vectors: [BackupPaidMediaVector]
        let chunkedVectorSHA256: String
    }

    private func file(_ url: URL, key: Data, nonce: Data, size: Int) -> BackupMediaSourceFile {
        BackupMediaSourceFile(url: url, key: key, nonce: nonce, expectedSize: Int64(size))
    }

    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func vectors() throws -> Vectors {
        try JSONDecoder().decode(Vectors.self, from: Data(contentsOf:
            root.appendingPathComponent("Tests/Fixtures/backup-paid-media-v1.json")))
    }

    func testMediaDerivationMatchesIndependentVector() throws {
        let fixture = try vectors()
        let keys = try BackupKeys(recoveryKey: BackupKeysVectorTests.vectorKey())
        XCTAssertEqual(BackupKeysVectorTests.hex(keys.archiveKey), fixture.archiveKeyHex)
        var derived = Set<Data>()
        for vector in fixture.vectors {
            let key = try keys.mediaKey(attachmentId: vector.attachmentId)
            XCTAssertEqual(BackupKeysVectorTests.hex(key), vector.mediaKeyHex)
            // A second implementation (CryptoKit rather than libsignal) checks the retained independent values.
            let independent = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: keys.archiveKey), salt: Data(),
                info: Data(("msgr-backup-media:" + vector.attachmentId).utf8), outputByteCount: 32
            )
            XCTAssertEqual(key, independent.withUnsafeBytes { Data($0) })
            derived.insert(key)
        }
        XCTAssertEqual(derived.count, fixture.vectors.count)
    }

    func testMediaRoundTripsAtChunkBoundaries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("local")
        let destination = directory.appendingPathComponent("media")
        let key = try BackupKeys(recoveryKey: BackupKeysVectorTests.vectorKey())
            .mediaKey(attachmentId: XCTUnwrap(vectors().vectors.first).attachmentId)
        let localKey = Data(repeating: 0x11, count: 32)
        let localNonce = Data(repeating: 0x22, count: 12)
        let nonce = Data(repeating: 0x55, count: 12)
        for count in [0, 37, 1_048_576, 1_048_676, 2_097_152] {
            let plaintext = Data((0 ..< count).map { UInt8($0 % 251) })
            _ = try AttachmentCipher.seal(plaintext, to: source, key: localKey, nonce: localNonce)
            let sealed = try BackupPaidMedia.reencrypt(
                file(source, key: localKey, nonce: localNonce, size: count), mediaKey: key, nonce: nonce,
                to: destination
            )
            let object = try Data(contentsOf: destination)
            XCTAssertEqual(object.prefix(12), nonce)
            XCTAssertEqual(sealed.sealedLength, Int64(object.count))
            XCTAssertEqual(sealed.digest, Data(SHA256.hash(data: object)))
            XCTAssertEqual(try BackupPaidMedia.open(object, key: key, nonce: nonce, digest: sealed.digest), plaintext)
            if count > 0 {
                XCTAssertNil(object.range(of: plaintext))
            }
            if count >= 100 {
                XCTAssertNil(object.range(of: plaintext.prefix(100)))
            }
        }
        // Pin the normative XOR / BE-index / final-AAD contract through an independent retained digest.
        let plaintext = Data((0 ..< 1_048_676).map { UInt8($0 % 251) })
        let cipher = try AttachmentCipher.seal(plaintext, key: Data(repeating: 0x44, count: 32), nonce: nonce)
        XCTAssertEqual(BackupKeysVectorTests.hex(Data(SHA256.hash(data: cipher))), try vectors().chunkedVectorSHA256)
    }

    func testMediaRejectsTamperingAndCorruptLocalMediaIsNeverKept() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("local")
        let destination = directory.appendingPathComponent("media")
        let key = Data(repeating: 0x11, count: 32)
        let nonce = Data(repeating: 0x22, count: 12)
        let plaintext = Data(repeating: 0xAB, count: 1_048_676)
        _ = try AttachmentCipher.seal(plaintext, to: source, key: key, nonce: nonce)
        XCTAssertThrowsError(try BackupPaidMedia.reencrypt(
            file(source, key: Data(repeating: 0x99, count: 32), nonce: nonce, size: plaintext.count),
            mediaKey: key, nonce: nonce, to: destination
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let completion = try BackupPaidMedia.reencrypt(
            file(source, key: key, nonce: nonce, size: plaintext.count), mediaKey: key, nonce: nonce,
            to: destination
        )
        var object = try Data(contentsOf: destination)
        object[object.count - 1] ^= 1
        XCTAssertThrowsError(try BackupPaidMedia.open(object, key: key, nonce: nonce, digest: completion.digest))
        // Even a substituted digest cannot make a bad AEAD tag open.
        XCTAssertThrowsError(try BackupPaidMedia.open(
            object, key: key, nonce: nonce, digest: Data(SHA256.hash(data: object))
        ))
        var local = try Data(contentsOf: source)
        local[local.count - 1] ^= 1
        try local.write(to: source)
        let sealedSource = file(source, key: key, nonce: nonce, size: plaintext.count)
        XCTAssertThrowsError(try BackupPaidMedia.reencrypt(sealedSource, mediaKey: key, nonce: nonce, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "late failure left partial ciphertext")
        for size in [0, 15, local.count - 1] {
            try local.prefix(size).write(to: source)
            XCTAssertThrowsError(try BackupPaidMedia.reencrypt(
                sealedSource, mediaKey: key, nonce: nonce, to: destination
            ))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
        try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try BackupPaidMedia.reencrypt(
            file(source, key: key, nonce: nonce, size: 1), mediaKey: key, nonce: nonce, to: destination
        ))
    }
}
