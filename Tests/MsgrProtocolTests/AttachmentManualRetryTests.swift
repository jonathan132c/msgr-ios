import Foundation
import MsgrAPI
@testable import MsgrProtocol
import MsgrStorage
import XCTest

extension AttachmentReceiveTests {
    func testAManualRetryRechecksStateAfterClaiming() async throws {
        let root = try XCTUnwrap(directory)
        for becomesStored in [false, true] {
            let caseRoot = root.appendingPathComponent("stored-\(becomesStored)", isDirectory: true)
            try FileManager.default.createDirectory(at: caseRoot, withIntermediateDirectories: true)
            let delivered = try await deliver(
                AttachmentFixture.photo(side: 16), root: caseRoot, contentType: "image/jpeg"
            )
            let bob = delivered.bob
            let store = AttachmentFixture.store(for: bob, root: caseRoot)
            let local = try store.storeOutgoing(plaintext: Data([1, 2, 3]))
            let messages = bob.messages
            let messageID = delivered.messageID
            let claims = AttachmentDownloadClaims(now: {
                if becomesStored {
                    _ = try? messages.markStored(messageID: messageID, position: 0, file: local)
                } else {
                    try? messages.markFailed(messageID: messageID, position: 0)
                }
                return Date()
            })
            let downloader = AttachmentDownloader(
                messages: messages, client: bob.server.client,
                transport: URLSessionAttachmentTransport(session: bob.server.session), store: store, claims: claims
            )
            let before = bob.server.requests.count
            let report = await downloader.retryPending(messageID: messageID, position: 0)
            XCTAssertEqual(report, AttachmentDownloadReport())
            XCTAssertEqual(bob.server.requests.count, before, "a stale pending record must not mint a URL")
            XCTAssertEqual(
                try messages.attachment(messageID: messageID, position: 0).state,
                becomesStored ? .stored : .failed
            )
        }
    }

    func testAManualRetryRechecksProtectedDataAfterClaimingAndReleasesTheClaim() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(AttachmentFixture.photo(side: 16), root: root, contentType: "image/jpeg")
        let bob = delivered.bob
        let claims = AttachmentDownloadClaims()
        let availability = RetryProtectedData()
        let downloader = AttachmentDownloader(
            messages: bob.messages, client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session),
            store: AttachmentFixture.store(for: bob, root: root), claims: claims,
            isProtectedDataAvailable: { await availability.check() }
        )
        let before = bob.server.requests.count
        let report = await downloader.retryPending(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(report, AttachmentDownloadReport())
        XCTAssertEqual(bob.server.requests.count, before)
        let key = AttachmentDownloadClaims.key(messageID: delivered.messageID, position: 0)
        XCTAssertTrue(claims.claim(key, ignoringCooldown: true), "denied protected data must release the claim")
        claims.release(key)
    }

    func testAManualRetryNeverStealsAnActiveClaimOrClearsItsCooldown() {
        let claims = AttachmentDownloadClaims()
        XCTAssertTrue(claims.claim("image"))
        claims.deferRetry("image")
        XCTAssertFalse(claims.claim("image", ignoringCooldown: true))
        claims.release("image")
        XCTAssertFalse(claims.claim("image"), "the rejected tap must preserve the active worker's backoff")
        XCTAssertTrue(claims.claim("image", ignoringCooldown: true))
        XCTAssertFalse(claims.claim("image", ignoringCooldown: true), "two taps cannot own the same download")
        claims.release("image")
    }

    func testAManualRetryDoesNotFetchViewOnceConsumedOrOutgoingFiles() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(
            AttachmentFixture.photo(side: 16),
            root: root,
            contentType: "image/jpeg",
            viewOnce: true
        )
        let bob = delivered.bob
        let store = AttachmentFixture.store(for: bob, root: root)
        let downloader = AttachmentDownloader(
            messages: bob.messages, client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session), store: store
        )
        let before = bob.server.requests.count
        let pendingOnce = await downloader.retryPending(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(pendingOnce, AttachmentDownloadReport())
        let local = try store.storeOutgoing(plaintext: Data([1, 2, 3]))
        XCTAssertTrue(try bob.messages.markStored(messageID: delivered.messageID, position: 0, file: local))
        try store.delete(fileID: local.fileID)
        XCTAssertTrue(try bob.messages.markConsumed(messageID: delivered.messageID, position: 0))
        let consumed = await downloader.retryPending(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(consumed, AttachmentDownloadReport())
        let conversation = try bob.conversations.openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        let outgoingID = try bob.messages.insertOutgoingAttachment(
            conversationID: conversation, body: nil,
            attachments: [NewAttachment(
                remoteID: UUID().uuidString.lowercased(), contentType: "image/jpeg", size: 3,
                digest: Data(count: 32), transportKey: Data(count: 32), transportNonce: Data(count: 12), state: .pending
            )], timestamp: 1000
        )
        let outgoing = await downloader.retryPending(messageID: outgoingID, position: 0)
        XCTAssertEqual(outgoing, AttachmentDownloadReport())
        XCTAssertEqual(bob.server.requests.count, before)
        XCTAssertEqual(try bob.messages.attachment(messageID: delivered.messageID, position: 0).state, .consumed)
        XCTAssertEqual(try bob.messages.attachment(messageID: outgoingID, position: 0).state, .pending)
    }

    func testAManualImageRetryRefetchesCiphertextAfterATransientDownloadFailure() async throws {
        let root = try XCTUnwrap(directory)
        let payload = try AttachmentFixture.photo(side: 16)
        let delivered = try await deliver(payload, root: root, contentType: "image/jpeg")
        let bob = delivered.bob
        AttachmentFixture.scriptDownload(bob, id: delivered.id, serving: .transportFailure)
        bob.server.on(
            "GET \(AttachmentFixture.objectPath(delivered.id))",
            RouteResponse(status: 200, body: delivered.ciphertext)
        )
        let store = AttachmentFixture.store(for: bob, root: root)
        let downloader = AttachmentDownloader(
            messages: bob.messages, client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session), store: store
        )
        let first = await downloader.downloadPending()
        XCTAssertEqual(first.deferred, 1)
        XCTAssertEqual(try bob.messages.attachment(messageID: delivered.messageID, position: 0).state, .pending)
        let requests = bob.server.requests.count
        let retry = await downloader.retryPending(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(retry.stored, 1, "a user retry must not be swallowed by automatic backoff")
        XCTAssertEqual(bob.server.requests.count, requests + 2, "retry must fetch a new URL and ciphertext")
        let stored = try bob.messages.attachment(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(stored.state, .stored)
        XCTAssertEqual(try store.read(XCTUnwrap(stored.localFile)), try ImageMetadataStripper.strip(payload).data)
        let repeated = await downloader.retryPending(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(repeated, AttachmentDownloadReport())
        XCTAssertEqual(bob.server.requests.count, requests + 2, "stored content cannot be fetched again")
    }

    func testAManualRetryDoesNotFetchAPermanentlyFailedImage() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(AttachmentFixture.photo(side: 16), root: root, contentType: "image/jpeg")
        let bob = delivered.bob
        try bob.messages.markFailed(messageID: delivered.messageID, position: 0)
        let before = bob.server.requests.count
        let downloader = AttachmentDownloader(
            messages: bob.messages, client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session),
            store: AttachmentFixture.store(for: bob, root: root)
        )
        let report = await downloader.retryPending(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(report, AttachmentDownloadReport())
        XCTAssertEqual(bob.server.requests.count, before)
        let record = try bob.messages.attachment(messageID: delivered.messageID, position: 0)
        XCTAssertEqual(record.state, .failed)
        XCTAssertNil(record.transportKey)
    }
}

private actor RetryProtectedData {
    private var checks = 0

    func check() -> Bool {
        checks += 1
        return checks == 1
    }
}
