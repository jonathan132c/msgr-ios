import CryptoKit
import Foundation
import MsgrCore
@testable import MsgrProtocol
import Security
import XCTest

/// AC1: the chunked AEAD contract (docs/content-schema.md) — round trip, no plaintext in the ciphertext, tamper /
/// truncation / reorder / trailing-byte detection, the cross-client test vector, and file streaming equal to memory.
final class AttachmentCipherTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        XCTAssertEqual(SecRandomCopyBytes(kSecRandomDefault, count, &bytes), errSecSuccess)
        return Data(bytes)
    }

    private let key = AttachmentCipher.generateKey()
    private let nonce = AttachmentCipher.generateNonce()

    func testThreeMebibytesRoundTripWithoutLeakingPlaintext() throws {
        let plaintext = Self.random(3 * 1_048_576)
        let sealed = try AttachmentCipher.seal(plaintext, key: key, nonce: nonce)

        XCTAssertEqual(sealed.count, plaintext.count + 3 * 16, "three full chunks, one tag each")
        XCTAssertEqual(Int64(sealed.count), AttachmentLimits.sealedSize(plaintextCount: Int64(plaintext.count)))
        XCTAssertNil(sealed.range(of: plaintext.prefix(64)), "the plaintext's first 64 bytes appear in the ciphertext")
        XCTAssertEqual(try AttachmentCipher.open(sealed, key: key, nonce: nonce), plaintext)
    }

    func testAOneBitFlipAnywhereFailsToOpen() throws {
        let plaintext = Self.random(3 * 1_048_576 + 100)
        let sealed = try AttachmentCipher.seal(plaintext, key: key, nonce: nonce)
        let offsets = [
            0, // chunk 0 body
            1_048_576 + 3, // chunk 0 tag
            1_048_592 + 500, // chunk 1 body
            sealed.count - 1, // final chunk tag
        ]
        for offset in offsets {
            var tampered = sealed
            tampered[offset] ^= 0x01
            XCTAssertThrowsError(try AttachmentCipher.open(tampered, key: key, nonce: nonce), "offset \(offset)") {
                XCTAssertEqual($0 as? AttachmentCipherError, .authenticationFailed)
            }
        }
    }

    func testADroppedFinalChunkAReorderAndTrailingBytesFailToOpen() throws {
        let plaintext = Self.random(3 * 1_048_576 + 100)
        let sealed = try AttachmentCipher.seal(plaintext, key: key, nonce: nonce)
        let chunk = AttachmentCipher.sealedChunkSize

        // Truncated to the three full chunks: none of them carries the final flag.
        let dropped = sealed.prefix(3 * chunk)
        XCTAssertThrowsError(try AttachmentCipher.open(Data(dropped), key: key, nonce: nonce))

        // Truncated inside the final chunk.
        XCTAssertThrowsError(try AttachmentCipher.open(Data(sealed.dropLast(1)), key: key, nonce: nonce))

        // Chunks 0 and 1 swapped.
        var swapped = Data(sealed[chunk ..< 2 * chunk])
        swapped += sealed[0 ..< chunk]
        swapped += sealed[(2 * chunk)...]
        XCTAssertThrowsError(try AttachmentCipher.open(swapped, key: key, nonce: nonce))

        // Bytes appended after the final chunk.
        XCTAssertThrowsError(try AttachmentCipher.open(sealed + Data([0]), key: key, nonce: nonce))

        // The wrong key.
        XCTAssertThrowsError(try AttachmentCipher.open(sealed, key: AttachmentCipher.generateKey(), nonce: nonce))
    }

    func testEmptyInputIsOneEmptyFinalChunk() throws {
        let sealed = try AttachmentCipher.seal(Data(), key: key, nonce: nonce)
        XCTAssertEqual(sealed.count, 16)
        XCTAssertEqual(try AttachmentCipher.open(sealed, key: key, nonce: nonce), Data())
        XCTAssertThrowsError(try AttachmentCipher.open(Data(), key: key, nonce: nonce), "no final chunk at all")
    }

    func testAnExactMultipleOfTheChunkSizeEndsOnAFullFinalChunk() throws {
        let plaintext = Self.random(2 * 1_048_576)
        let sealed = try AttachmentCipher.seal(plaintext, key: key, nonce: nonce)
        XCTAssertEqual(sealed.count, 2 * AttachmentCipher.sealedChunkSize)
        XCTAssertEqual(try AttachmentCipher.open(sealed, key: key, nonce: nonce), plaintext)
        XCTAssertThrowsError(
            try AttachmentCipher.open(Data(sealed.prefix(AttachmentCipher.sealedChunkSize)), key: key, nonce: nonce),
            "the first chunk alone was not sealed as final"
        )
    }

    /// The contract's test vector, identical on every client (docs/content-schema.md).
    func testTheContractVectorReproducesItsLengthAndDigest() throws {
        let vectorKey = Data(repeating: 0x44, count: 32)
        let vectorNonce = Data(repeating: 0x55, count: 12)
        let plaintext = Data((0 ..< 1_048_676).map { UInt8($0 % 251) })

        let sealed = try AttachmentCipher.seal(plaintext, key: vectorKey, nonce: vectorNonce)

        XCTAssertEqual(sealed.count, 1_048_708)
        XCTAssertEqual(
            SHA256.hash(data: sealed).map { String(format: "%02x", $0) }.joined(),
            "2692b291c6c5b0079c360ea89925b29d1f16a6d56a636b93fd013b72dc0ddefa"
        )
        XCTAssertEqual(try AttachmentCipher.open(sealed, key: vectorKey, nonce: vectorNonce), plaintext)
    }

    /// The shared contract fixture (contracts/schemas/chunked-aead-v1.json, published with contracts/msgr-5-5-ios.yaml
    /// for MSGR-5.4-ANDROID, MSGR-9.2-ANDROID and MSGR-9.3-IOS) is what this cipher produces: its parameters, its
    /// vector's length and SHA-256, its chunk nonce and its associated data.
    func testTheSharedContractFixtureMatchesTheCipher() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("contracts/schemas/chunked-aead-v1.json")
        let contract = try JSONDecoder().decode(ChunkedAEADContract.self, from: Data(contentsOf: url))

        XCTAssertEqual(contract.keyBytes, AttachmentCipher.keySize)
        XCTAssertEqual(contract.baseNonceBytes, AttachmentCipher.nonceSize)
        XCTAssertEqual(contract.chunkPlaintextBytes + contract.tagBytes, AttachmentCipher.sealedChunkSize)

        let vector = contract.vector
        let plaintext = Data((0 ..< vector.plaintextBytes).map { UInt8($0 % 251) })
        let sealed = try AttachmentCipher.seal(
            plaintext,
            key: Self.bytes(hex: vector.keyHex),
            nonce: Self.bytes(hex: vector.baseNonceHex)
        )
        XCTAssertEqual(sealed.count, vector.outputBytes)
        XCTAssertEqual(SHA256.hash(data: sealed).map { String(format: "%02x", $0) }.joined(), vector.outputSha256)

        let nonce = contract.chunkNonceVector
        XCTAssertEqual(
            try AttachmentCipher.chunkNonce(base: Self.bytes(hex: nonce.baseNonceHex), index: nonce.index),
            try Self.bytes(hex: nonce.nonceHex)
        )
        XCTAssertFalse(contract.associatedDataVectors.isEmpty)
        for aad in contract.associatedDataVectors {
            let expected = try Self.bytes(hex: aad.hex)
            XCTAssertEqual(AttachmentCipher.associatedData(index: aad.index, final: aad.final), expected)
        }
    }

    func testChunkNoncesAndAssociatedDataFollowTheContract() {
        let base = Data(repeating: 0x55, count: 12)
        XCTAssertEqual(AttachmentCipher.chunkNonce(base: base, index: 0), base)
        XCTAssertEqual(
            [UInt8](AttachmentCipher.chunkNonce(base: base, index: 0x0102_0304)),
            [0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x54, 0x57, 0x56, 0x51]
        )
        XCTAssertEqual([UInt8](AttachmentCipher.associatedData(index: 1, final: false)), [0, 0, 0, 1, 0])
        XCTAssertEqual([UInt8](AttachmentCipher.associatedData(index: 2, final: true)), [0, 0, 0, 2, 1])
    }

    func testAMalformedKeyOrNonceIsRefused() {
        XCTAssertThrowsError(try AttachmentCipher.seal(Data([1]), key: Data(count: 16), nonce: nonce)) {
            XCTAssertEqual($0 as? AttachmentCipherError, .invalidKey)
        }
        XCTAssertThrowsError(try AttachmentCipher.seal(Data([1]), key: key, nonce: Data(count: 8))) {
            XCTAssertEqual($0 as? AttachmentCipherError, .invalidNonce)
        }
        XCTAssertEqual(AttachmentCipher.generateKey().count, 32)
        XCTAssertEqual(AttachmentCipher.generateNonce().count, 12)
        XCTAssertNotEqual(AttachmentCipher.generateKey(), AttachmentCipher.generateKey())
    }

    func testStreamingAFileProducesTheInMemoryBytesAndDigest() throws {
        let root = try XCTUnwrap(directory)
        let plaintext = Self.random(2 * 1_048_576 + 7)
        let source = root.appendingPathComponent("plain")
        try plaintext.write(to: source)
        let sealedURL = root.appendingPathComponent("sealed")

        let result = try AttachmentCipher.seal(fileAt: source, to: sealedURL, key: key, nonce: nonce)

        let sealed = try Data(contentsOf: sealedURL)
        XCTAssertEqual(sealed, try AttachmentCipher.seal(plaintext, key: key, nonce: nonce))
        XCTAssertEqual(result.plaintextSize, Int64(plaintext.count))
        XCTAssertEqual(result.ciphertextSize, Int64(sealed.count))
        XCTAssertEqual(result.digest, Data(SHA256.hash(data: sealed)))
        XCTAssertEqual(try AttachmentCipher.digest(ofFileAt: sealedURL), result.digest)

        var opened = Data()
        var lastFlags: [Bool] = []
        try AttachmentCipher.open(fileAt: sealedURL, key: key, nonce: nonce) { chunk, last in
            opened += chunk
            lastFlags.append(last)
        }
        XCTAssertEqual(opened, plaintext)
        XCTAssertEqual(lastFlags, [false, false, true])
    }
}

/// The parts of contracts/schemas/chunked-aead-v1.json the cipher is checked against.
private struct ChunkedAEADContract: Decodable {
    struct Vector: Decodable {
        let keyHex: String
        let baseNonceHex: String
        let plaintextBytes: Int
        let outputBytes: Int
        let outputSha256: String
    }

    struct NonceVector: Decodable {
        let baseNonceHex: String
        let index: UInt32
        let nonceHex: String
    }

    struct AADVector: Decodable {
        let index: UInt32
        let final: Bool
        let hex: String
    }

    let keyBytes: Int
    let baseNonceBytes: Int
    let tagBytes: Int
    let chunkPlaintextBytes: Int
    let vector: Vector
    let chunkNonceVector: NonceVector
    let associatedDataVectors: [AADVector]
}

private extension AttachmentCipherTests {
    static func bytes(hex: String) throws -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            try data.append(XCTUnwrap(UInt8(hex[index ..< next], radix: 16), "not hex: \(hex)"))
            index = next
        }
        return data
    }
}
