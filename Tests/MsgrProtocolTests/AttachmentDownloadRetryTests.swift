import Foundation
import MsgrAPI
@testable import MsgrProtocol
import MsgrStorage
import XCTest

extension AttachmentReceiveTests {
    func testRepeatedPassesShareTransientFailureBackoff() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 9, count: 100), root: root)
        let bob = delivered.bob
        AttachmentFixture.scriptDownload(bob, id: delivered.id, serving: .transportFailure)
        bob.server.on(
            "GET \(AttachmentFixture.objectPath(delivered.id))",
            .transportFailure,
            RouteResponse(status: 200, body: delivered.ciphertext)
        )
        let clock = DownloadRetryClock()
        let claims = AttachmentDownloadClaims(now: { clock.now() })
        func make() -> AttachmentDownloader {
            AttachmentDownloader(
                messages: bob.messages, client: bob.server.client,
                transport: URLSessionAttachmentTransport(session: bob.server.session),
                store: AttachmentFixture.store(for: bob, root: root), claims: claims
            )
        }
        let first = await make().downloadPending()
        let requestCount = bob.server.requests.count
        let second = await make().downloadPending()
        XCTAssertEqual(first.deferred, 1)
        XCTAssertEqual(second.stored, 0)
        XCTAssertEqual(bob.server.requests.count, requestCount, "a deferred row was fetched again without backoff")
        XCTAssertEqual(try bob.messages.attachments(messageID: delivered.messageID).first?.state, .pending)
        clock.advance(4)
        _ = await make().downloadPending()
        XCTAssertEqual(bob.server.requests.count, requestCount)
        clock.advance(1)
        _ = await make().downloadPending()
        XCTAssertEqual(bob.server.requests.count, requestCount + 2)
        clock.advance(9)
        _ = await make().downloadPending()
        XCTAssertEqual(bob.server.requests.count, requestCount + 2)
        clock.advance(1)
        let recovered = await make().downloadPending()
        XCTAssertEqual(recovered.stored, 1)
    }

    func testLockedPassesMakeNoRequestsAndUnlockAllowsDownload() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 9, count: 100), root: root)
        let bob = delivered.bob
        AttachmentFixture.scriptDownload(
            bob,
            id: delivered.id,
            serving: RouteResponse(status: 200, body: delivered.ciphertext)
        )
        let availability = DownloadAvailability()
        let downloader = AttachmentDownloader(
            messages: bob.messages, client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session),
            store: AttachmentFixture.store(for: bob, root: root),
            isProtectedDataAvailable: { await availability.isAvailable }
        )
        let before = bob.server.requests.count
        _ = await downloader.downloadPending()
        _ = await downloader.downloadPending()
        XCTAssertEqual(bob.server.requests.count, before)
        await availability.unlock()
        let recovered = await downloader.downloadPending()
        XCTAssertEqual(recovered.stored, 1)
    }

    func testLocalStoreIOFailureDoesNotFetchAgainUntilCooldown() async throws {
        let root = try XCTUnwrap(directory)
        let delivered = try await deliver(Data(repeating: 9, count: 100), root: root)
        let bob = delivered.bob
        AttachmentFixture.scriptDownload(
            bob,
            id: delivered.id,
            serving: RouteResponse(status: 200, body: delivered.ciphertext)
        )
        let badRoot = root.appendingPathComponent("not-a-directory")
        try Data([0]).write(to: badRoot)
        let downloader = AttachmentDownloader(
            messages: bob.messages, client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session),
            store: EncryptedAttachmentStore(root: badRoot)
        )
        let first = await downloader.downloadPending()
        XCTAssertEqual(first.deferred, 1)
        let before = bob.server.requests.count
        _ = await downloader.downloadPending()
        XCTAssertEqual(bob.server.requests.count, before)
        XCTAssertEqual(try bob.messages.attachments(messageID: delivered.messageID).first?.state, .pending)
    }
}

private final class DownloadRetryClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1000)

    func now() -> Date {
        lock.withLock { date }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { date.addTimeInterval(seconds) }
    }
}

private actor DownloadAvailability {
    private(set) var isAvailable = false
    func unlock() {
        isAvailable = true
    }
}
