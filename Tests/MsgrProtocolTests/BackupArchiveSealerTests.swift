import CryptoKit
import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-9.4-IOS AC4 (vector half): the archive's sealed object is the base nonce followed by the shared chunked AEAD —
/// streamed through `BackupObjectSealer` in uneven pieces, the contract vector (key 0x44 × 32, nonce 0x55 × 12,
/// 1 048 676 bytes of n mod 251) seals to exactly its documented 1 048 708 bytes and SHA-256 after the 12-byte prefix,
/// and one flipped bit anywhere fails to open.
final class BackupArchiveSealerTests: XCTestCase {
    private static let key = Data(repeating: 0x44, count: 32)
    private static let nonce = Data(repeating: 0x55, count: 12)
    private static let digest = "2692b291c6c5b0079c360ea89925b29d1f16a6d56a636b93fd013b72dc0ddefa"

    private var directory: URL?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupArchiveSealer-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func hex(_ data: some Sequence<UInt8>) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    func testTheStreamedSealerReproducesTheChunkedAEADVectorAfterTheNoncePrefix() throws {
        let plaintext = Data((0 ..< 1_048_676).map { UInt8($0 % 251) })
        let destination = try XCTUnwrap(directory).appendingPathComponent("vector", isDirectory: false)
        let sealer = try BackupObjectSealer(key: Self.key, nonce: Self.nonce, destination: destination)
        var offset = 0
        for step in [1, 4095, 700_000, 344_000, 4580] {
            try sealer.write(plaintext.subdata(in: offset ..< min(offset + step, plaintext.count)))
            offset = min(offset + step, plaintext.count)
        }
        XCTAssertEqual(offset, plaintext.count)
        let size = try sealer.finish()

        let object = try Data(contentsOf: destination)
        XCTAssertEqual(Int64(object.count), size)
        XCTAssertEqual(object.prefix(12), Self.nonce)
        let sealed = object.dropFirst(12)
        XCTAssertEqual(sealed.count, 1_048_708)
        XCTAssertEqual(Self.hex(SHA256.hash(data: sealed)), Self.digest)
        XCTAssertEqual(object, try BackupArchive.seal(plaintext, key: Self.key, nonce: Self.nonce))
        XCTAssertEqual(try BackupArchive.open(object, key: Self.key), plaintext)
    }

    func testAnExactChunkMultipleEndsOnAFullFinalChunk() throws {
        let plaintext = Data(repeating: 0x07, count: AttachmentCipher.chunkSize * 2)
        let destination = try XCTUnwrap(directory).appendingPathComponent("exact", isDirectory: false)
        let sealer = try BackupObjectSealer(key: Self.key, nonce: Self.nonce, destination: destination)
        try sealer.write(plaintext)
        try sealer.finish()
        let object = try Data(contentsOf: destination)
        XCTAssertEqual(object.count, 12 + plaintext.count + 2 * AttachmentCipher.tagSize)
        XCTAssertEqual(object, try BackupArchive.seal(plaintext, key: Self.key, nonce: Self.nonce))
    }

    func testAFlippedBitTheWrongKeyOrATruncationFailsToOpen() throws {
        let object = try BackupArchive.seal(Data("archive".utf8), key: Self.key, nonce: Self.nonce)
        for index in [0, 11, 12, object.count - 1] {
            var tampered = object
            tampered[index] ^= 0x01
            XCTAssertThrowsError(try BackupArchive.open(tampered, key: Self.key), "byte \(index)") { error in
                XCTAssertEqual(error as? AttachmentCipherError, .authenticationFailed)
            }
        }
        XCTAssertThrowsError(try BackupArchive.open(object, key: Data(repeating: 0x45, count: 32)))
        XCTAssertThrowsError(try BackupArchive.open(object.prefix(20), key: Self.key))
    }
}
