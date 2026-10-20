import CryptoKit
import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// The download path: an incoming attachment is applied `pending` with the envelope (no download inside it), then
/// `AttachmentDownloader` fetches the ciphertext, verifies its digest BEFORE decrypting, re-seals it under a per-file
/// key (AC4's wrapping, on macOS) and drops the transport key; a tampered download is `failed` and leaves no file; a
/// network failure leaves the row `pending`.
final class AttachmentReceiveTests: XCTestCase {
    var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice sends `payload` as a file to Bob; returns Bob's stored message id, the attachment id and the ciphertext
    /// the
    /// object store received.
    struct Delivered {
        let bob: MessagingParty
        let messageID: String
        let id: String
        let ciphertext: Data
    }

    func deliver(
        _ payload: Data, root: URL, contentType: String = "application/pdf", viewOnce: Bool = false
    ) async throws -> Delivered {
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let id = UUID().uuidString.lowercased()
        let source = OutgoingAttachmentSource(
            content: .data(payload), contentType: contentType, fileName: "contract.pdf",
            durationMs: nil, viewOnce: viewOnce
        )
        let prepared = try MessageSender.prepare(source)
        AttachmentFixture.scriptUpload(
            alice,
            id: id,
            contentLength: AttachmentLimits.sealedSize(plaintextCount: prepared.size)
        )
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        try await AttachmentFixture.sender(for: alice, root: root).sendAttachment(
            conversationID: conversation,
            source: source
        )
        let ciphertext = try XCTUnwrap(
            alice.server.requests("PUT \(AttachmentFixture.objectPath(id))").first?.httpBody
        )
        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case let .storedAttachment(messageID, _) = outcome else {
            XCTFail("expected .storedAttachment, got \(outcome)")
            throw UnexpectedOutcome()
        }
        return Delivered(bob: bob, messageID: messageID, id: id, ciphertext: ciphertext)
    }

    private func downloader(for party: MessagingParty, root: URL) -> AttachmentDownloader {
        AttachmentDownloader(
            messages: party.messages,
            client: party.server.client,
            transport: URLSessionAttachmentTransport(session: party.server.session),
            store: AttachmentFixture.store(for: party, root: root)
        )
    }

    func testADownloadIsVerifiedThenStoredUnderItsOwnKey() async throws {
        let root = try XCTUnwrap(directory)
        let payload = Data((0 ..< 1_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let delivered = try await deliver(payload, root: root)
        let (bob, messageID, id) = (delivered.bob, delivered.messageID, delivered.id)
        let ciphertext = delivered.ciphertext

        // Applied with the envelope: pending, transport key held, nothing requested from the object store yet.
        let pending = try XCTUnwrap(bob.messages.attachments(messageID: messageID).first)
        XCTAssertEqual(pending.state, .pending)
        XCTAssertTrue(bob.server.requests.allSatisfy { $0.url?.path().contains("attachments") != true })

        AttachmentFixture.scriptDownload(bob, id: id, serving: RouteResponse(status: 200, body: ciphertext))
        let report = await downloader(for: bob, root: root).downloadPending()
        XCTAssertEqual(report, AttachmentDownloadReport(stored: 1))

        let stored = try XCTUnwrap(bob.messages.attachments(messageID: messageID).first)
        XCTAssertEqual(stored.state, .stored)
        XCTAssertNil(stored.transportKey, "the transport key outlived the download")
        XCTAssertNil(stored.transportNonce)
        let local = try XCTUnwrap(stored.localFile)
        let store = AttachmentFixture.store(for: bob, root: root)
        XCTAssertEqual(try store.read(local), payload)

        // AC4's wrapping: the file on disk is NOT the transport ciphertext and does not open under the transport key.
        let fileURL = try XCTUnwrap(store.url(for: local.fileID))
        let onDisk = try Data(contentsOf: fileURL)
        XCTAssertNotEqual(onDisk, ciphertext)
        let transportKey = try XCTUnwrap(pending.transportKey)
        let transportNonce = try XCTUnwrap(pending.transportNonce)
        XCTAssertThrowsError(try AttachmentCipher.open(onDisk, key: transportKey, nonce: transportNonce))
        XCTAssertEqual(try AttachmentCipher.open(onDisk, key: local.key, nonce: local.nonce), payload)
        XCTAssertNil(onDisk.range(of: payload.prefix(64)), "plaintext on disk")
        XCTAssertEqual(try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try store.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // A second pass finds nothing to do.
        let again = await downloader(for: bob, root: root).downloadPending()
        XCTAssertEqual(again, AttachmentDownloadReport())
    }

    /// Actors are reentrant at every `await`: a second pass that starts while the first is suspended inside the object
    /// store GET must not fetch the same file again, on the same downloader or on another one sharing the claims.
    func testOverlappingPassesFetchAPendingFileOnce() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 3, count: 2000), root: root)
        let (bob, messageID, id) = (delivered.bob, delivered.messageID, delivered.id)
        AttachmentFixture.scriptDownload(bob, id: id, serving: RouteResponse(status: 200, body: delivered.ciphertext))
        let transport = GatedTransport(inner: URLSessionAttachmentTransport(session: bob.server.session))
        let claims = AttachmentDownloadClaims()
        func make() -> AttachmentDownloader {
            AttachmentDownloader(
                messages: bob.messages,
                client: bob.server.client,
                transport: transport,
                store: AttachmentFixture.store(for: bob, root: root),
                claims: claims
            )
        }
        let first = make()

        let firstPass = Task { await first.downloadPending() }
        await transport.firstGetStarted()
        let sameInstance = await first.downloadPending()
        let otherInstance = await make().downloadPending(conversationID: nil)
        await transport.release()
        let firstReport = await firstPass.value

        let getCount = await transport.getCount
        XCTAssertEqual(getCount, 1, "an overlapping pass fetched the same file again")
        XCTAssertEqual(sameInstance, AttachmentDownloadReport())
        XCTAssertEqual(otherInstance, AttachmentDownloadReport())
        XCTAssertEqual(firstReport, AttachmentDownloadReport(stored: 1))
        XCTAssertEqual(try bob.messages.attachments(messageID: messageID).first?.state, .stored)
    }

    func testATamperedDownloadIsFailedAndLeavesNoFile() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 7, count: 4000), root: root)
        let (bob, messageID, id) = (delivered.bob, delivered.messageID, delivered.id)
        let ciphertext = delivered.ciphertext
        var tampered = ciphertext
        tampered[10] ^= 0x01
        AttachmentFixture.scriptDownload(bob, id: id, serving: RouteResponse(status: 200, body: tampered))

        let report = await downloader(for: bob, root: root).downloadPending()

        XCTAssertEqual(report, AttachmentDownloadReport(failed: 1))
        let row = try XCTUnwrap(bob.messages.attachments(messageID: messageID).first)
        XCTAssertEqual(row.state, .failed)
        XCTAssertNil(row.transportKey)
        let store = AttachmentFixture.store(for: bob, root: root)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: store.root.path)) ?? []
        XCTAssertEqual(files.filter { UUID(uuidString: $0) != nil }, [], "a file was kept for a tampered download")
    }

    func testAnUnreachableObjectStoreLeavesTheRowPending() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 9, count: 100), root: root)
        let (bob, messageID, id) = (delivered.bob, delivered.messageID, delivered.id)
        AttachmentFixture.scriptDownload(bob, id: id, serving: .transportFailure)

        let report = await downloader(for: bob, root: root).downloadPending()

        XCTAssertEqual(report, AttachmentDownloadReport(deferred: 1))
        let row = try XCTUnwrap(bob.messages.attachments(messageID: messageID).first)
        XCTAssertEqual(row.state, .pending)
        XCTAssertNotNil(row.transportKey, "a retryable failure dropped the key")
    }

    /// An object-store 403 is an expired presigned URL (valid 10 minutes; a background session may start the GET
    /// later), not a missing file: the row stays pending with its key, and the next pass re-mints the URL.
    func testAnObjectStore403LeavesTheRowPendingWithItsKey() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 9, count: 100), root: root)
        let (bob, messageID, id) = (delivered.bob, delivered.messageID, delivered.id)
        AttachmentFixture.scriptDownload(bob, id: id, serving: RouteResponse(status: 403, body: Data()))

        let report = await downloader(for: bob, root: root).downloadPending()

        XCTAssertEqual(report, AttachmentDownloadReport(deferred: 1))
        let row = try XCTUnwrap(bob.messages.attachments(messageID: messageID).first)
        XCTAssertEqual(row.state, .pending)
        XCTAssertNotNil(row.transportKey, "an expired download URL dropped the only key")
    }

    func testAnExpiredAttachmentIsFailed() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 9, count: 100), root: root)
        let (bob, messageID, id) = (delivered.bob, delivered.messageID, delivered.id)
        bob.server.on(
            "GET /v1/attachments/\(id)/download-url",
            .json(404, #"{"error":{"code":"NOT_FOUND","message":"no such attachment","requestId":"r"}}"#)
        )

        let report = await downloader(for: bob, root: root).downloadPending()

        XCTAssertEqual(report, AttachmentDownloadReport(failed: 1))
        XCTAssertEqual(try bob.messages.attachments(messageID: messageID).first?.state, .failed)
    }

    func testIngestChecksTheDigestBeforeDecrypting() throws {
        let root = try XCTUnwrap(directory)
        let store = EncryptedAttachmentStore(root: root.appendingPathComponent("store", isDirectory: true))
        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let transport = root.appendingPathComponent("download")
        let sealed = try AttachmentCipher.seal(Data("hello".utf8), to: transport, key: key, nonce: nonce)

        XCTAssertThrowsError(
            try store.ingest(
                transportCiphertextAt: transport,
                transportKey: key,
                transportNonce: nonce,
                digest: Data(repeating: 0, count: 32)
            )
        ) { XCTAssertEqual($0 as? AttachmentStoreError, .digestMismatch) }

        let file = try store.ingest(
            transportCiphertextAt: transport,
            transportKey: key,
            transportNonce: nonce,
            digest: sealed.digest
        )
        XCTAssertNotEqual(file.key, key, "the stored file reused the transport key")
        XCTAssertEqual(try store.read(file), Data("hello".utf8))

        let temp = try store.exportProtectedTemp(file, fileName: "greeting.txt")
        XCTAssertEqual(temp.pathExtension, "txt")
        XCTAssertEqual(try Data(contentsOf: temp), Data("hello".utf8))
        store.closeTemp(temp)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path), "closeTemp left the plaintext")

        try store.delete(fileID: file.fileID)
        XCTAssertThrowsError(try store.read(file))
        XCTAssertNil(store.url(for: "../../etc/passwd"), "a non-UUID file name resolved")
    }
}

/// A guard that must fail the test (never skip it) when `apply` does not store the attachment.
private struct UnexpectedOutcome: Error {}

/// A transport whose FIRST `get` suspends until `release()`, so a test can start a second pass while the first is
/// mid-download. Later calls pass straight through (no deadlock when the code under test does fetch twice).
private actor GatedTransport: AttachmentObjectTransport {
    let inner: URLSessionAttachmentTransport
    private(set) var getCount = 0
    private var started = false
    private var released = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var gate: CheckedContinuation<Void, Never>?

    init(inner: URLSessionAttachmentTransport) {
        self.inner = inner
    }

    func put(fileAt file: URL, to url: URL, headers: [String: String]) async throws(MsgrAPIError) {
        try await inner.put(fileAt: file, to: url, headers: headers)
    }

    func get(from url: URL) async throws(MsgrAPIError) -> URL {
        getCount += 1
        if getCount == 1 {
            started = true
            startedWaiter?.resume()
            startedWaiter = nil
            if !released {
                await withCheckedContinuation { gate = $0 }
            }
        }
        return try await inner.get(from: url)
    }

    /// Returns once the first `get` is suspended at the gate.
    func firstGetStarted() async {
        if started {
            return
        }
        await withCheckedContinuation { startedWaiter = $0 }
    }

    func release() {
        released = true
        gate?.resume()
        gate = nil
    }
}
