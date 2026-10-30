import CryptoKit
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-7.6-IOS: the published producer vectors of contracts/schemas/linked-history-transfer-v1.json (the contract
/// MSGR-12.8-DESKTOP imports) are what the PRODUCTION codecs produce. Every value is recomputed here from the
/// production key exchange, part-key derivation, chunked AEAD and manifest / index encoders, and the receiving side
/// (`HistoryTransferEnvelope.open`, `HistoryArchiveReader`) opens them — a missing file or a drifted byte fails.
final class LinkedHistoryTransferVectorTests: XCTestCase {
    private static func contract() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("contracts/schemas/linked-history-transfer-v1.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func section(_ path: String...) throws -> [String: Any] {
        var current = try contract()
        for key in path {
            current = try XCTUnwrap(current[key] as? [String: Any], "missing section \(key)")
        }
        return current
    }

    private static func string(_ object: [String: Any], _ key: String) throws -> String {
        try XCTUnwrap(object[key] as? String, "missing \(key)")
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index ..< next], radix: 16) ?? 0)
            index = next
        }
        return data
    }

    private static let binding = HistoryTransferEnvelope.Binding(
        aci: "00000000-0000-4000-8000-000000000001",
        deviceId: 2,
        linkCode: "L"
    )

    func testThePolicyParametersAreTheProductionRules() throws {
        let contract = try Self.contract()
        let policy = try Self.section("policy")
        XCTAssertEqual(contract["name"] as? String, "msgr-linked-history-transfer-v1")
        XCTAssertEqual(contract["version"] as? Int, HistoryTransferRules.version)
        XCTAssertEqual(policy["mediaWindowDays"] as? Int, HistoryTransferRules.mediaWindowDays)
        XCTAssertEqual((policy["expirySeconds"] as? NSNumber)?.int64Value, HistoryTransferRules.expirySeconds)
        XCTAssertEqual(policy["maxUploadAttempts"] as? Int, HistoryTransferRules.maxUploadAttempts)
        let keyExchange = try Self.section("keyExchange")
        XCTAssertEqual(
            keyExchange["decisionValues"] as? [String],
            [HistoryTransferEnvelope.Decision.transfer.rawValue, HistoryTransferEnvelope.Decision.startFresh.rawValue]
        )
        let archive = try Self.section("archive")
        XCTAssertEqual(try Self.bytes(Self.string(archive, "partNonceHex")), HistoryArchiver.partNonce)
    }

    /// contracts/msgr-7-6-ios.yaml's field list and `optional` facts are exactly what the production encoder writes:
    /// every field on a transfer, only the non-optional ones on Start fresh.
    func testTheContractProposalsWireFactsAreTheEncodersOutput() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("contracts/msgr-7-6-ios.yaml")
        let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        let start = try XCTUnwrap(lines.firstIndex(of: "    fields:"))
        let fields = lines[(start + 1)...].prefix { $0.hasPrefix("    - ") }.map { String($0.dropFirst(6)) }
        var optional: [String: Bool] = [:]
        var current: String?
        for line in lines {
            if line.hasPrefix("      "), !line.hasPrefix("        "), line.hasSuffix(":") {
                current = String(line.dropFirst(6).dropLast())
            } else if let field = current, line.hasPrefix("        optional: ") {
                optional[field] = line.hasSuffix("true")
            }
        }
        let transfer = HistoryTransferEnvelope.Plaintext(
            binding: Self.binding,
            archive: HistoryTransferEnvelope.Archive(
                archiveId: "a",
                archiveKey: Data(count: 32),
                indexAttachmentId: "i",
                indexDigest: Data(count: 32),
                expiresAt: 1
            )
        )
        let transferKeys = try XCTUnwrap(JSONSerialization.jsonObject(with: transfer.encoded()) as? [String: Any]).keys
        let freshKeys = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: HistoryTransferEnvelope.Plaintext(startFreshFor: Self.binding).encoded()
            ) as? [String: Any]
        ).keys
        XCTAssertEqual(Set(fields), Set(transferKeys), "the proposal lists exactly the encoder's fields")
        XCTAssertEqual(Set(optional.keys), Set(fields), "every field carries an optional fact")
        XCTAssertEqual(Set(optional.filter { !$0.value }.keys), Set(freshKeys), "required = present on Start fresh")
    }

    func testTheKeyExchangeVectorIsReproducedByTheProductionSeal() throws {
        let vector = try Self.section("vectors", "keyExchange")
        let newDevice = try PrivateKey(Self.bytes(Self.string(vector, "newDevicePrivateHex")))
        let ephemeral = try PrivateKey(Self.bytes(Self.string(vector, "ephemeralPrivateHex")))
        XCTAssertEqual(Self.hex(newDevice.publicKey.serialize()), try Self.string(vector, "newDevicePublicHex"))
        XCTAssertEqual(Self.hex(ephemeral.publicKey.serialize()), try Self.string(vector, "ephemeralPublicHex"))
        let agreement = ephemeral.keyAgreement(with: newDevice.publicKey)
        XCTAssertEqual(Self.hex(agreement), try Self.string(vector, "agreementHex"))
        XCTAssertEqual(
            try Self.hex(HistoryTransferEnvelope.derivedKey(agreement: agreement)),
            try Self.string(vector, "derivedKeyHex")
        )

        let transfer = HistoryTransferEnvelope.Plaintext(
            binding: Self.binding,
            archive: HistoryTransferEnvelope.Archive(
                archiveId: "00000000-0000-4000-8000-0000000000a1",
                archiveKey: Data(repeating: 0x44, count: 32),
                indexAttachmentId: "00000000-0000-4000-8000-0000000000b1",
                indexDigest: Data(repeating: 0x55, count: 32),
                expiresAt: 1_800_086_400_000
            )
        )
        XCTAssertEqual(
            String(bytes: transfer.encoded(), encoding: .utf8),
            try Self.string(vector, "transferPlaintext")
        )
        let nonce = try Self.bytes(Self.string(vector, "nonceHex"))
        let sealed = try HistoryTransferEnvelope.seal(
            transfer.encoded(),
            to: newDevice.publicKey.serialize(),
            ephemeral: ephemeral,
            nonce: nonce
        )
        XCTAssertEqual(sealed.ciphertext.base64EncodedString(), try Self.string(vector, "transferSealedBase64"))
        XCTAssertEqual(HistoryTransferEnvelope.open(sealed, with: newDevice, expecting: Self.binding), transfer)

        let fresh = HistoryTransferEnvelope.Plaintext(startFreshFor: Self.binding)
        XCTAssertEqual(
            String(bytes: fresh.encoded(), encoding: .utf8),
            try Self.string(vector, "startFreshPlaintext")
        )
        let freshSealed = try HistoryTransferEnvelope.seal(
            fresh.encoded(),
            to: newDevice.publicKey.serialize(),
            ephemeral: ephemeral,
            nonce: nonce
        )
        XCTAssertEqual(freshSealed.ciphertext.base64EncodedString(), try Self.string(vector, "startFreshSealedBase64"))
    }

    func testTheArchiveVectorIsReproducedByTheProductionCodec() throws {
        let vector = try Self.section("vectors", "archive")
        let archiveKey = try Self.bytes(Self.string(vector, "archiveKeyHex"))
        let key0 = try HistoryArchiver.partKey(archiveKey: archiveKey, index: 0)
        let key1 = try HistoryArchiver.partKey(archiveKey: archiveKey, index: 1)
        let keyIndex = try HistoryArchiver.partKey(archiveKey: archiveKey, index: HistoryArchiver.indexPart)
        XCTAssertEqual(Self.hex(key0), try Self.string(vector, "part0KeyHex"))
        XCTAssertEqual(Self.hex(key1), try Self.string(vector, "part1KeyHex"))
        XCTAssertEqual(Self.hex(keyIndex), try Self.string(vector, "indexKeyHex"))

        // The manifest round-trips through the production decoder and encoder byte for byte.
        let manifestText = try Self.string(vector, "manifest")
        let manifest = try XCTUnwrap(
            HistoryArchiveCodec.decode(HistoryArchiveManifest.self, from: Data(manifestText.utf8))
        )
        XCTAssertEqual(String(bytes: manifest.encoded(), encoding: .utf8), manifestText)
        XCTAssertNil(manifest.messages[1].body, "an absent optional field is omitted, never null")

        let part0 = try AttachmentCipher.seal(manifest.encoded(), key: key0, nonce: HistoryArchiver.partNonce)
        XCTAssertEqual(part0.base64EncodedString(), try Self.string(vector, "part0Base64"))
        XCTAssertEqual(Self.hex(Data(SHA256.hash(data: part0))), try Self.string(vector, "part0Sha256"))
        let part1 = try AttachmentCipher.seal(
            Self.bytes(Self.string(vector, "part1PlaintextHex")),
            key: key1,
            nonce: HistoryArchiver.partNonce
        )
        XCTAssertEqual(part1.base64EncodedString(), try Self.string(vector, "part1Base64"))
        XCTAssertEqual(Self.hex(Data(SHA256.hash(data: part1))), try Self.string(vector, "part1Sha256"))

        let indexText = try Self.string(vector, "index")
        let index = try XCTUnwrap(HistoryArchiveCodec.decode(HistoryArchiveIndex.self, from: Data(indexText.utf8)))
        XCTAssertEqual(String(bytes: index.encoded(), encoding: .utf8), indexText)
        XCTAssertEqual(index.parts.map(\.digest), [Data(SHA256.hash(data: part0)), Data(SHA256.hash(data: part1))])
        let indexPart = try AttachmentCipher.seal(index.encoded(), key: keyIndex, nonce: HistoryArchiver.partNonce)
        XCTAssertEqual(indexPart.base64EncodedString(), try Self.string(vector, "indexBase64"))
        XCTAssertEqual(Self.hex(Data(SHA256.hash(data: indexPart))), try Self.string(vector, "indexSha256"))
    }

    /// The receiving side (`HistoryArchiveReader`) opens the published bytes: index, manifest and media part.
    func testThePublishedArchiveOpensWithTheProductionReader() throws {
        let vector = try Self.section("vectors", "archive")
        let archiveKey = try Self.bytes(Self.string(vector, "archiveKeyHex"))
        let manifest = try XCTUnwrap(
            HistoryArchiveCodec.decode(HistoryArchiveManifest.self, from: Data(Self.string(vector, "manifest").utf8))
        )
        let index = try XCTUnwrap(
            HistoryArchiveCodec.decode(HistoryArchiveIndex.self, from: Data(Self.string(vector, "index").utf8))
        )
        let indexDigest = try Self.bytes(Self.string(vector, "indexSha256"))
        let archive = HistoryTransferEnvelope.Archive(
            archiveId: manifest.archiveId,
            archiveKey: archiveKey,
            indexAttachmentId: "00000000-0000-4000-8000-0000000000b1",
            indexDigest: indexDigest,
            expiresAt: manifest.expiresAt
        )
        let indexBytes = try XCTUnwrap(Data(base64Encoded: Self.string(vector, "indexBase64")))
        let opened = try HistoryArchiveReader.index(indexBytes, archive: archive, now: manifest.createdAt)
        XCTAssertEqual(opened, index)
        XCTAssertThrowsError(
            try HistoryArchiveReader.index(indexBytes, archive: archive, now: manifest.expiresAt)
        ) { error in
            XCTAssertEqual(error as? HistoryArchiveReadError, .expired, "the published decision expires at expiresAt")
        }
        let openedManifest = try HistoryArchiveReader.manifest(
            XCTUnwrap(Data(base64Encoded: Self.string(vector, "part0Base64"))),
            part: opened.parts[0],
            archive: archive
        )
        XCTAssertEqual(openedManifest, manifest)
        XCTAssertEqual(
            try HistoryArchiveReader.open(
                part: XCTUnwrap(Data(base64Encoded: Self.string(vector, "part1Base64"))),
                index: 1,
                digest: opened.parts[1].digest,
                archiveKey: archiveKey
            ),
            Data([1, 2, 3])
        )
    }
}
