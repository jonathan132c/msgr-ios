import CryptoKit
import Foundation
import LibSignalClient
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.6-IOS: the phone's history export over its REAL encrypted stores and the production crypto, opened on the
/// receiving side by the production reader with the key the decision envelope delivered.
final class HistoryArchiverTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func phone() throws -> HistoryPhone {
        try HistoryPhone(directory: XCTUnwrap(directory))
    }

    /// Unique bytes per file, so a plaintext scan can find them.
    private static func payload(_ tag: UInt8, count: Int = 4096) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(tag)) })
    }

    // MARK: - AC1: all text, exactly the eligible media boundary

    func testTheArchiveCarriesAllTextAndExactlyTheMediaBoundary() async throws {
        let phone = try phone()
        let cutoff = HistoryPhone.cutoff
        let oldText = try phone.text("from last year", at: cutoff - 300 * 86_400_000)
        let recentText = try phone.text("yesterday", at: HistoryPhone.linkStart - 86_400_000)
        let tooOld = try phone.media(Self.payload(1), at: cutoff - 1)
        let atCutoff = try phone.media(Self.payload(2), at: cutoff)
        let recent = try phone.media(Self.payload(3, count: AttachmentCipher.chunkSize + 17), at: cutoff + 1000)
        try phone.media(Self.payload(4), at: cutoff + 2000, viewOnce: true)
        try phone.media(Self.payload(5), at: cutoff + 3000, state: .failed)
        try phone.media(Self.payload(6), at: cutoff + 4000, viewOnce: true, state: .consumed)

        try await phone.transfer().transfer(phone.session(), to: phone.newDevice.publicKey.serialize())

        let (manifest, media) = try phone.imported()
        let ids = manifest.messages.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "each entry once")
        XCTAssertEqual(ids.count, 8, "every text row, attachment messages included")
        XCTAssertTrue(ids.contains(oldText), "text has no age limit")
        XCTAssertEqual(manifest.messages.first { $0.id == recentText }?.body, "yesterday")
        XCTAssertEqual(manifest.media.map(\.messageId), [atCutoff, recent], "exactly >= cutoff, stored, not view-once")
        XCTAssertFalse(manifest.media.map(\.messageId).contains(tooOld), "one millisecond before the cutoff stays")
        XCTAssertEqual(manifest.mediaCutoff, cutoff)
        XCTAssertEqual(media[1], Self.payload(2))
        XCTAssertEqual(media[2], Self.payload(3, count: AttachmentCipher.chunkSize + 17), "a multi-chunk file")
        XCTAssertEqual(media.count, 2)
        XCTAssertEqual(manifest.aci, HistoryPhone.aci)
        XCTAssertEqual(manifest.deviceId, 2)
        XCTAssertEqual(manifest.expiresAt, HistoryTransferRules.expiresAt(createdAt: HistoryPhone.linkStart))
    }

    func testNoPlaintextIsStagedOnDiskOrSentToTheRelay() async throws {
        let phone = try phone()
        let secret = Self.payload(9, count: 64 * 1024)
        let body = "plaintext-marker-\(UUID().uuidString)"
        try phone.text(body, at: HistoryPhone.linkStart - 1000)
        try phone.media(secret, at: HistoryPhone.linkStart - 2000)
        var seenDuringRun: [URL: Data] = [:]
        let session = phone.session()
        let export = try phone.messages.historyExport(mediaCutoff: HistoryPhone.cutoff)
        let work = phone.workDirectory.appendingPathComponent("scan", isDirectory: true)
        let root = phone.directory

        _ = try HistoryArchiver.write(export, session: session, attachments: phone.attachments, to: work) { _ in
            seenDuringRun.merge(HistoryPhone.files(under: root)) { _, new in new }
        }
        try await phone.transfer().transfer(session, to: phone.newDevice.publicKey.serialize())

        let everything = Array(seenDuringRun.values) + Array(phone.relay.storedObjects.values)
        XCTAssertFalse(everything.isEmpty)
        for data in everything {
            XCTAssertNil(data.range(of: secret.prefix(256)), "no media plaintext on disk or at the relay")
            XCTAssertNil(data.range(of: Data(body.utf8)), "no message text on disk or at the relay")
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: phone.attachments.root.appendingPathComponent("tmp").path),
            "never a decrypted temp file"
        )
    }

    // MARK: - AC2: corruption, interruption, replay

    func testATamperedPartFailsAuthenticationAndAWrongDigestFailsBeforeDecrypting() async throws {
        let phone = try phone()
        try phone.text("hello", at: HistoryPhone.linkStart - 1000)
        try await phone.transfer().transfer(phone.session(), to: phone.newDevice.publicKey.serialize())
        let archive = try XCTUnwrap(phone.receivedDecision().archive)
        let indexBytes = try XCTUnwrap(phone.relay.object(archive.indexAttachmentId))
        let index = try HistoryArchiveReader.index(indexBytes, archive: archive, now: HistoryPhone.linkStart)
        let part = try XCTUnwrap(index.parts.first)
        var ciphertext = try XCTUnwrap(phone.relay.object(part.attachmentId))
        ciphertext[ciphertext.startIndex + 3] ^= 0x01

        XCTAssertThrowsError(try HistoryArchiveReader.manifest(ciphertext, part: part, archive: archive)) { error in
            XCTAssertEqual(error as? HistoryArchiveReadError, .digestMismatch, "transport damage: digest first")
        }
        let tamperedButNamed = HistoryArchiveIndex.Part(
            index: 0,
            attachmentId: part.attachmentId,
            size: part.size,
            digest: Data(SHA256.hash(data: ciphertext))
        )
        XCTAssertThrowsError(
            try HistoryArchiveReader.manifest(ciphertext, part: tamperedButNamed, archive: archive)
        ) { error in
            XCTAssertEqual(error as? HistoryArchiveReadError, .authenticationFailed, "a forged digest still fails AEAD")
        }
        let swapped = HistoryArchiveIndex.Part(index: 1, attachmentId: "", size: 0, digest: part.digest)
        XCTAssertThrowsError(
            try HistoryArchiveReader.open(
                part: XCTUnwrap(phone.relay.object(part.attachmentId)),
                index: swapped.index,
                digest: swapped.digest,
                archiveKey: archive.archiveKey
            )
        ) { error in
            XCTAssertEqual(error as? HistoryArchiveReadError, .authenticationFailed, "a part under another index")
        }
    }

    func testAnInterruptedArchiveResumesWithoutDuplicateEntries() throws {
        struct Killed: Error {}
        let phone = try phone()
        try phone.text("one", at: HistoryPhone.linkStart - 3000)
        try phone.media(Self.payload(1), at: HistoryPhone.linkStart - 2000)
        try phone.media(Self.payload(2), at: HistoryPhone.linkStart - 1000)
        let session = phone.session()
        let work = phone.workDirectory.appendingPathComponent(session.archiveId, isDirectory: true)
        let first = try phone.messages.historyExport(mediaCutoff: HistoryPhone.cutoff)

        XCTAssertThrowsError(
            try HistoryArchiver.write(first, session: session, attachments: phone.attachments, to: work) { index in
                if index == 1 {
                    throw Killed()
                }
            }
        )
        let part0 = try Data(contentsOf: HistoryArchiver.url(of: 0, in: work))
        XCTAssertFalse(FileManager.default.fileExists(atPath: HistoryArchiver.url(of: 2, in: work).path))
        // The phone keeps receiving while the transfer is interrupted.
        try phone.text("arrived meanwhile", at: HistoryPhone.linkStart + 1)
        let second = try phone.messages.historyExport(mediaCutoff: HistoryPhone.cutoff)

        let parts = try HistoryArchiver.write(second, session: session, attachments: phone.attachments, to: work)

        XCTAssertEqual(parts.map(\.index), [0, 1, 2])
        XCTAssertEqual(try Data(contentsOf: HistoryArchiver.url(of: 0, in: work)), part0, "the frozen manifest")
        let manifest = try XCTUnwrap(
            HistoryArchiveCodec.decode(
                HistoryArchiveManifest.self,
                from: AttachmentCipher.open(
                    part0,
                    key: HistoryArchiver.partKey(archiveKey: session.archiveKey, index: 0),
                    nonce: HistoryArchiver.partNonce
                )
            )
        )
        XCTAssertEqual(manifest.messages.count, 3, "the resumed archive lists each entry once, nothing added")
        XCTAssertEqual(Set(manifest.messages.map(\.id)).count, 3)
        XCTAssertEqual(manifest.media.map(\.part), [1, 2])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: work.path)
            .filter { $0.hasSuffix("sealing") }
        XCTAssertEqual(leftovers, [], "no partial part survives")
    }

    func testAFailedUploadResumesWithoutUploadingAnyPartTwice() async throws {
        let phone = try phone()
        try phone.text("one", at: HistoryPhone.linkStart - 2000)
        try phone.media(Self.payload(1), at: HistoryPhone.linkStart - 1000)
        let session = phone.session()
        let transfer = phone.transfer()
        // Part 0 uploads; part 1 fails every allowed attempt.
        phone.relay.fail(file: "1.part", times: HistoryTransferRules.maxUploadAttempts)
        do throws(HistoryTransferFailure) {
            try await transfer.transfer(session, to: phone.newDevice.publicKey.serialize())
            XCTFail("the upload budget is spent")
        } catch {
            XCTAssertEqual(error, .uploadFailed)
        }
        XCTAssertEqual(phone.relay.uploadAttempts, 1 + HistoryTransferRules.maxUploadAttempts, "bounded retries")
        XCTAssertFalse(session.isConsumed, "no key leaves before every part is uploaded")
        XCTAssertTrue(phone.delivery.bodies.isEmpty, "no decision for the failed attempt")

        try await transfer.transfer(session, to: phone.newDevice.publicKey.serialize())

        XCTAssertEqual(phone.relay.uploads(of: "0.part"), 1, "the manifest was never uploaded twice")
        XCTAssertEqual(phone.relay.uploads(of: "1.part"), 1)
        XCTAssertEqual(phone.relay.storedObjects.count, 3, "manifest, one media part, index")
        XCTAssertTrue(session.isConsumed)
        XCTAssertEqual(try phone.imported().manifest.messages.count, 2)
    }

    func testAConsumedOneTimeKeyIsNeverReused() async throws {
        let phone = try phone()
        try phone.text("one", at: HistoryPhone.linkStart - 1000)
        let session = phone.session()
        let transfer = phone.transfer()
        try await transfer.transfer(session, to: phone.newDevice.publicKey.serialize())
        XCTAssertTrue(session.isConsumed)

        do throws(HistoryTransferFailure) {
            try await transfer.transfer(session, to: phone.newDevice.publicKey.serialize())
            XCTFail("a replay under the consumed key must be refused")
        } catch {
            XCTAssertEqual(error, .keyConsumed)
        }
        let export = try phone.messages.historyExport(mediaCutoff: HistoryPhone.cutoff)
        XCTAssertThrowsError(
            try HistoryArchiver.write(export, session: session, attachments: phone.attachments, to: phone.workDirectory)
        ) { error in
            XCTAssertEqual(error as? HistoryTransferFailure, .keyConsumed)
        }
        XCTAssertEqual(phone.delivery.bodies.count, 1, "exactly one key ever left")
        let fresh = phone.session()
        XCTAssertNotEqual(fresh.archiveKey, session.archiveKey, "a new approval gets a fresh key")
    }

    // MARK: - No approved transfer

    func testARevokedRecipientGetsNoArchiveAndNoKey() async throws {
        let phone = try phone()
        try phone.text("one", at: HistoryPhone.linkStart - 1000)
        let session = phone.session()
        do throws(HistoryTransferFailure) {
            try await phone.transfer(linked: false).transfer(session, to: phone.newDevice.publicKey.serialize())
            XCTFail("an unlinked device must get nothing")
        } catch {
            XCTAssertEqual(error, .recipientUnavailable)
        }
        XCTAssertEqual(phone.relay.uploadAttempts, 0)
        XCTAssertTrue(phone.delivery.bodies.isEmpty)
        XCTAssertFalse(session.isConsumed)
    }

    func testStartFreshSendsADecisionWithoutAnyArchiveOrKey() async throws {
        let phone = try phone()
        try phone.text("one", at: HistoryPhone.linkStart - 1000)
        try await phone.transfer().startFresh(phone.binding, to: phone.newDevice.publicKey.serialize())
        let decision = try phone.receivedDecision()
        XCTAssertEqual(decision.decision, .startFresh)
        XCTAssertNil(decision.archive)
        XCTAssertEqual(phone.relay.uploadAttempts, 0)
    }

    func testTheKeyOpensOnlyForTheAuthorizedDevice() async throws {
        let phone = try phone()
        try phone.text("one", at: HistoryPhone.linkStart - 1000)
        try await phone.transfer().transfer(phone.session(), to: phone.newDevice.publicKey.serialize())
        let body = try XCTUnwrap(phone.delivery.bodies.first)
        XCTAssertNil(HistoryTransferEnvelope.open(body, with: PrivateKey.generate(), expecting: phone.binding))
        let otherDevice = HistoryTransferEnvelope.Binding(aci: HistoryPhone.aci, deviceId: 3, linkCode: "L")
        XCTAssertNil(HistoryTransferEnvelope.open(body, with: phone.newDevice, expecting: otherDevice))
        XCTAssertNotNil(HistoryTransferEnvelope.open(body, with: phone.newDevice, expecting: phone.binding))
    }

    /// No recovery key is involved: the transfer sources never reach the secure-backup key material.
    func testNoRecoveryKeyIsInvolved() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/MsgrProtocol", isDirectory: true)
        let files = [
            "HistoryArchiver.swift",
            "HistoryArchiveManifest.swift",
            "HistoryTransfer.swift",
            "HistoryTransferEnvelope.swift",
        ]
        for name in files {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            for forbidden in ["RecoveryKey(", "BackupKeys", "backupArchiveKey", "KeychainItem"] {
                XCTAssertFalse(text.contains(forbidden), "\(name) touches \(forbidden)")
            }
        }
    }
}
