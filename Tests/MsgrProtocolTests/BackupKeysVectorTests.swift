import Foundation
import LibSignalClient
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-9.3-IOS AC2: the secure-backup key derivation of docs/secure-backups.md. The vector is read from the doc, so
/// the
/// document Android and the server read can never drift from what this client derives.
final class BackupKeysVectorTests: XCTestCase {
    /// The doc's `### Vector: contract` fields.
    static func vector() throws -> [String: String] {
        let doc = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/secure-backups.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        let section = try NSRegularExpression(pattern: #"### Vector: contract\n\n((?:- .+\n?)+)"#)
        let line = try NSRegularExpression(pattern: #"- (.+?): `(.*)`"#)
        let match = try XCTUnwrap(
            section.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            "docs/secure-backups.md lost its vector"
        )
        let block = try String(text[XCTUnwrap(Range(match.range(at: 1), in: text))])
        var fields: [String: String] = [:]
        for item in line.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
            guard let key = Range(item.range(at: 1), in: block), let value = Range(item.range(at: 2), in: block)
            else { continue }
            fields[String(block[key])] = String(block[value])
        }
        return fields
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func bytes(hex: String) throws -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            try data.append(XCTUnwrap(UInt8(hex[index ..< next], radix: 16)))
            index = next
        }
        return data
    }

    /// The vector's recovery key, parsed from its documented grouped form.
    static func vectorKey() throws -> RecoveryKey {
        try XCTUnwrap(RecoveryKey(XCTUnwrap(vector()["recovery key"])))
    }

    func testTheDocumentedKeyIsTheDocumentedBytes() throws {
        let vector = try Self.vector()
        let key = try Self.vectorKey()
        XCTAssertEqual(Self.hex(key.value), vector["recovery key bytes (hex)"])
        XCTAssertEqual(key.value, Data((0 ..< 40).map { UInt8($0) }))
    }

    func testTheVectorDerivesExactlyTheDocumentedBackupIdAuthPublicKeyAndArchiveKey() throws {
        let vector = try Self.vector()
        let keys = try BackupKeys(recoveryKey: Self.vectorKey())
        XCTAssertEqual(Self.hex(keys.backupId), vector["backupId (hex)"])
        XCTAssertEqual(keys.backupId.count, 16)
        XCTAssertEqual(Self.hex(keys.authPublicKey), vector["auth public key (hex)"])
        XCTAssertEqual(keys.authPublicKey.count, 33)
        XCTAssertEqual(keys.authPublicKey.first, 0x05)
        XCTAssertEqual(Self.hex(keys.archiveKey), vector["archiveKey (hex)"])
        XCTAssertEqual(keys.archiveKey.count, 32)
        // The auth key's 32 bytes are the HKDF output itself, and LibSignalClient's public key agrees.
        try XCTAssertEqual(keys.authPrivateKey().publicKey.serialize(), keys.authPublicKey)
        let expectedAuth = try hkdf(
            outputLength: 32,
            inputKeyMaterial: Self.vectorKey().value,
            salt: Data(),
            info: Data("msgr-backup-auth".utf8)
        )
        XCTAssertEqual(keys.authKeyBytes, expectedAuth)
    }

    func testAKeyDifferingInOneCharacterDerivesADifferentArchiveKey() throws {
        let original = try Self.vectorKey()
        var characters = Array(original.encoded)
        characters[63] = characters[63] == "h" ? "j" : "h"
        let changed = try XCTUnwrap(RecoveryKey(String(characters)))
        XCTAssertNotEqual(changed.value, original.value, "the one-character change must reach the key bytes")
        let originalKeys = try BackupKeys(recoveryKey: original)
        let changedKeys = try BackupKeys(recoveryKey: changed)
        XCTAssertNotEqual(originalKeys.archiveKey, changedKeys.archiveKey)
        XCTAssertNotEqual(originalKeys.backupId, changedKeys.backupId)
        XCTAssertNotEqual(originalKeys.authPublicKey, changedKeys.authPublicKey)
    }

    func testTheStoredKeysRebuildTheSameKeysWithoutTheRecoveryKey() throws {
        let derived = try BackupKeys(recoveryKey: Self.vectorKey())
        let rebuilt = try BackupKeys(
            authKeyBytes: derived.authKeyBytes,
            archiveKey: derived.archiveKey,
            backupId: derived.backupId
        )
        XCTAssertEqual(rebuilt.authPublicKey, derived.authPublicKey)
        XCTAssertThrowsError(try BackupKeys(
            authKeyBytes: Data(count: 31),
            archiveKey: derived.archiveKey,
            backupId: derived.backupId
        )) {
            XCTAssertEqual($0 as? BackupKeyError, .invalidKey)
        }
        XCTAssertThrowsError(try BackupKeys(
            authKeyBytes: derived.authKeyBytes,
            archiveKey: Data(count: 32),
            backupId: Data(count: 15)
        ))
    }

    func testAMediaKeyIsHKDFOverTheArchiveKeyPerAttachment() throws {
        let keys = try BackupKeys(recoveryKey: Self.vectorKey())
        let first = try keys.mediaKey(attachmentId: "a1")
        XCTAssertEqual(first.count, 32)
        let expected = try hkdf(
            outputLength: 32,
            inputKeyMaterial: keys.archiveKey,
            salt: Data(),
            info: Data("msgr-backup-media:a1".utf8)
        )
        XCTAssertEqual(first, expected)
        XCTAssertNotEqual(first, try keys.mediaKey(attachmentId: "a2"))
    }
}
