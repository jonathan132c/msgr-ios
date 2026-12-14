import CryptoKit
import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS AC1: the PUBLISHED history vector (contracts/schemas/linked-history-transfer-v1.json, the bytes
/// MSGR-7.6-IOS produced and MSGR-12.8-DESKTOP imports) through the production decision opener, importer, reader,
/// attachment store and encrypted store.
///
/// The published decision's `indexDigest` is a 0x55 placeholder, NOT the digest of the published index part (the two
/// vector sections were never chained). So the positive import uses a decision re-sealed by the PRODUCTION
/// `HistoryTransferEnvelope.seal` with `indexDigest = indexSha256` and every other field identical; the untouched
/// published decision is used as the corrupt-archive (digest mismatch) case.
final class HistoryImporterVectorTests: XCTestCase {
    private var environment: HistoryImportEnvironment?

    override func setUpWithError() throws {
        environment = try HistoryImportEnvironment()
    }

    override func tearDown() {
        environment?.cleanup()
    }

    private func contract() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("contracts/schemas/linked-history-transfer-v1.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func section(_ path: String...) throws -> [String: Any] {
        var current = try contract()
        for key in path {
            current = try XCTUnwrap(current[key] as? [String: Any], "missing section \(key)")
        }
        return current
    }

    private func field(_ object: [String: Any], _ key: String) throws -> String {
        try XCTUnwrap(object[key] as? String, "missing \(key)")
    }

    private func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index ..< next], radix: 16) ?? 0)
            index = next
        }
        return data
    }

    private var binding: HistoryTransferEnvelope.Binding {
        .init(aci: "00000000-0000-4000-8000-000000000001", deviceId: 2, linkCode: "L")
    }

    private func newDeviceKey() throws -> PrivateKey {
        try PrivateKey(bytes(field(section("vectors", "keyExchange"), "newDevicePrivateHex")))
    }

    private func sealedBody(_ key: String) throws -> ProvisioningEnvelopeBody {
        let exchange = try section("vectors", "keyExchange")
        return try ProvisioningEnvelopeBody(
            ephemeralPublicKey: bytes(field(exchange, "ephemeralPublicHex")),
            nonce: bytes(field(exchange, "nonceHex")),
            ciphertext: XCTUnwrap(Data(base64Encoded: field(exchange, key)))
        )
    }

    private func publishedParts() throws -> [String: Data] {
        let archive = try section("vectors", "archive")
        return try [
            "00000000-0000-4000-8000-0000000000b1": XCTUnwrap(Data(base64Encoded: field(archive, "indexBase64"))),
            "00000000-0000-4000-8000-0000000000c0": XCTUnwrap(Data(base64Encoded: field(archive, "part0Base64"))),
            "00000000-0000-4000-8000-0000000000c1": XCTUnwrap(Data(base64Encoded: field(archive, "part1Base64"))),
        ]
    }

    private func openedDecision() throws -> HistoryTransferEnvelope.Plaintext {
        try XCTUnwrap(
            HistoryTransferEnvelope.open(sealedBody("transferSealedBase64"), with: newDeviceKey(), expecting: binding)
        )
    }

    func testThePublishedArchiveImportsAllTextAndItsInWindowMedia() async throws {
        let environment = try XCTUnwrap(environment)
        let published = try openedDecision()
        let archive = try XCTUnwrap(published.archive)
        let indexSha = try bytes(field(section("vectors", "archive"), "indexSha256"))
        XCTAssertNotEqual(archive.indexDigest, indexSha, "the published decision is not chained to the published index")
        let resealed = HistoryTransferEnvelope.Plaintext(
            binding: published.binding,
            archive: HistoryTransferEnvelope.Archive(
                archiveId: archive.archiveId, archiveKey: archive.archiveKey,
                indexAttachmentId: archive.indexAttachmentId, indexDigest: indexSha, expiresAt: archive.expiresAt
            )
        )
        let body = try HistoryTransferEnvelope.seal(
            resealed.encoded(), to: newDeviceKey().publicKey.serialize()
        )
        let decision = try XCTUnwrap(
            HistoryTransferEnvelope.open(body, with: newDeviceKey(), expecting: binding)
        )
        let key = OneTimeArchiveKey(copying: archive.archiveKey)
        let fetcher = try SpyHistoryFetcher(publishedParts())
        let importDecision = try XCTUnwrap(HistoryImportDecision(decision))

        let outcome = await environment.importer(fetcher, now: { 1_800_000_000_000 }, linkStartedAt: 1_800_000_000_000)
            .run(importDecision, key: key)

        XCTAssertEqual(outcome, .imported(messages: 2, media: 1))
        XCTAssertTrue(key.isWiped, "the archive key is wiped afterwards")
        XCTAssertEqual(try environment.count("SELECT count(*) FROM messages WHERE conversation_id = 'c1'"), 2)
        XCTAssertEqual(try environment.body(ofMessageAt: 1_799_000_000_000), "Hi")
        let stored = try XCTUnwrap(environment.storedAttachment())
        XCTAssertEqual(stored.contentType, "image/jpeg")
        XCTAssertEqual(stored.state, "stored")
        XCTAssertEqual(try environment.attachments.read(stored.file), Data([1, 2, 3]), "part 1's plaintext")
        XCTAssertEqual(try environment.importMarker(), archive.archiveId)
        for url in fetcher.downloadedFiles {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "downloaded ciphertext is deleted")
        }
    }

    func testStartFreshImportsNothing() throws {
        let environment = try XCTUnwrap(environment)
        let opened = try XCTUnwrap(
            HistoryTransferEnvelope.open(
                sealedBody("startFreshSealedBase64"), with: newDeviceKey(), expecting: binding
            )
        )

        XCTAssertEqual(opened.decision, .startFresh)
        XCTAssertNil(opened.archive, "no archive, no key")
        XCTAssertNil(HistoryImportDecision(opened), "there is nothing for an importer to run")
        XCTAssertEqual(try environment.count("SELECT count(*) FROM messages"), 0)
        XCTAssertTrue(environment.sealedFiles().isEmpty)
    }

    /// The untouched published decision names a digest that is not the index part's: bytes arrived whose SHA-256 is
    /// wrong, so it is the transport-failure outcome and nothing is decrypted or written.
    func testThePublishedPlaceholderDigestIsADigestMismatchAndImportsNothing() async throws {
        let environment = try XCTUnwrap(environment)
        let published = try openedDecision()
        let archive = try XCTUnwrap(published.archive)
        let key = OneTimeArchiveKey(copying: archive.archiveKey)
        let fetcher = try SpyHistoryFetcher(publishedParts())
        let importDecision = try XCTUnwrap(HistoryImportDecision(published))

        let outcome = await environment.importer(fetcher, now: { 1_800_000_000_000 }, linkStartedAt: 1_800_000_000_000)
            .run(importDecision, key: key)

        XCTAssertEqual(outcome, .digestMismatch)
        XCTAssertEqual(fetcher.requested, ["00000000-0000-4000-8000-0000000000b1"], "only the index was fetched")
        XCTAssertTrue(key.isWiped)
        XCTAssertEqual(try environment.count("SELECT count(*) FROM messages"), 0)
        XCTAssertNil(try environment.importMarker())
    }

    func testADecisionForAnotherAccountDeviceOrSessionIsRefused() throws {
        let body = try sealedBody("transferSealedBase64")
        let key = try newDeviceKey()
        for other in [
            HistoryTransferEnvelope.Binding(aci: "00000000-0000-4000-8000-000000000009", deviceId: 2, linkCode: "L"),
            HistoryTransferEnvelope.Binding(aci: binding.aci, deviceId: 3, linkCode: "L"),
            HistoryTransferEnvelope.Binding(aci: binding.aci, deviceId: 2, linkCode: "other"),
        ] {
            XCTAssertNil(HistoryTransferEnvelope.open(body, with: key, expecting: other), "\(other.deviceId)")
        }
    }
}
