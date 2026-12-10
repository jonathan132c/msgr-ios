import CryptoKit
import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import Observation
import XCTest

/// The real model's retry crosses the protocol witness and shell into the encrypted transport.
@MainActor
final class ImageDownloadRetryWiringTests: XCTestCase {
    func testModelRetryRefetchesAPendingPhotoThroughTheLiveMessagingWitness() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try seedPhoto(root: root)
        defer { try? fixture.database.close() }
        let launch = LaunchDatabase { fixture.database }
        let credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "test-password")
        let server = RouteStubURLProtocol.makeServer(credential: credential)
        let session = Self.stubSession()
        defer { session.invalidateAndCancel() }
        let urlRoute = "GET /v1/attachments/\(fixture.remoteID)/download-url"
        let objectRoute = "GET /objects/\(fixture.remoteID)"
        server.on(urlRoute, .json(200, "{\"downloadUrl\":\"https://\(server.host)/objects/\(fixture.remoteID)\"}"))
        server.on(objectRoute, .transportFailure, RouteResponse(status: 200, body: fixture.ciphertext))
        let store = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
        let live = LiveConversationMessaging(
            database: launch, keychain: fixture.keychain, baseURL: server.client.baseURL, credential: credential,
            preferences: { .defaults }, linkMetadata: LinkPreviewFetcher(), sounds: { nil },
            donations: nil, transport: URLSessionAttachmentTransport(session: session),
            attachmentStore: store, downloadClaims: AttachmentDownloadClaims(now: { Date(timeIntervalSince1970: 1) }),
            session: session
        )
        let messaging: any ConversationMessaging = live
        await messaging.fetchPendingAttachments(conversationID: ConversationFixture.conversationID)
        XCTAssertEqual(server.requests(urlRoute).count, 1)
        XCTAssertEqual(server.requests(objectRoute).count, 1)
        XCTAssertEqual(try fixture.messages.attachment(messageID: fixture.messageID, position: 0).state, .pending)
        let other = try fixture.conversations.openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        await messaging.retryAttachment(conversationID: other, messageID: fixture.messageID, position: 0)
        XCTAssertEqual(server.requests.count, 2, "a different conversation cannot retry this photo")
        XCTAssertEqual(try fixture.messages.attachment(messageID: fixture.messageID, position: 0).state, .pending)
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID, makeStore: { fixture.messages }, messaging: messaging,
            attachments: LocalConversationAttachmentAccess(database: launch, store: store), calendar: fixture.calendar
        )
        model.start()
        defer { model.stop() }
        await observed("pending thumbnail") {
            model.rows.contains(where: { $0.id == fixture.messageID })
                && model.isRetryableMediaDownload(messageID: fixture.messageID, position: 0)
        }
        await model.retryMediaDownload(messageID: fixture.messageID, position: 0)
        XCTAssertEqual(server.requests(urlRoute).count, 2, "the live witness must mint a fresh URL")
        XCTAssertEqual(server.requests(objectRoute).count, 2, "the live witness must download fresh ciphertext")
        let record = try fixture.messages.attachment(messageID: fixture.messageID, position: 0)
        XCTAssertEqual(record.state, .stored)
        XCTAssertEqual(try store.read(XCTUnwrap(record.localFile)), fixture.plaintext)
        await observed("downloaded photo thumbnail") {
            model.rows.first(where: { $0.id == fixture.messageID })?.attachments.first?.kind == .photo
        }
    }

    /// An ephemeral session whose every request is answered by `RouteStubURLProtocol`.
    private static func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private struct SeededRetry: Sendable {
        let database: MsgrDatabase
        let keychain: InMemoryKeychain
        let messages: MessageStore
        let conversations: ConversationStore
        let calendar: Calendar
        let messageID: String
        let remoteID: String
        let plaintext: Data
        let ciphertext: Data
    }

    private func seedPhoto(root: URL) throws -> SeededRetry {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        try ConversationFixture.seed(conversations: conversations, messages: messages, calendar: calendar)
        let remoteID = UUID().uuidString.lowercased()
        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let plaintext = UITestFixtureMedia.photo()
        let ciphertext = try AttachmentCipher.seal(plaintext, key: key, nonce: nonce)
        let outcome = try messages.apply(
            .attachment(timestamp: 1000, body: "Retry photo", attachments: [NewAttachment(
                remoteID: remoteID, contentType: "image/jpeg", size: Int64(plaintext.count),
                digest: Data(SHA256.hash(data: ciphertext)), transportKey: key, transportNonce: nonce, state: .pending
            )]),
            guid: UUID().uuidString, sourceAci: ConversationFixture.peerAci, sourceDeviceId: 1, receivedAt: 1000
        )
        guard case let .storedAttachment(messageID, _) = outcome else {
            XCTFail("no incoming photo")
            throw MsgrStorageError.writeFailed
        }
        return SeededRetry(
            database: database, keychain: keychain, messages: messages, conversations: conversations,
            calendar: calendar, messageID: messageID, remoteID: remoteID,
            plaintext: plaintext, ciphertext: ciphertext
        )
    }

    private func observed(_ description: String, _ predicate: @escaping @MainActor () -> Bool) async {
        let signal = expectation(description: description)
        let observer = RetryObservation(predicate: predicate, signal: signal)
        observer.arm()
        await fulfillment(of: [signal], timeout: 2)
    }
}

@MainActor
private final class RetryObservation {
    let predicate: @MainActor () -> Bool
    let signal: XCTestExpectation
    private var done = false

    init(predicate: @escaping @MainActor () -> Bool, signal: XCTestExpectation) {
        self.predicate = predicate
        self.signal = signal
    }

    func arm() {
        guard !done else { return }
        let satisfied = withObservationTracking { predicate() } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        if satisfied {
            done = true
            signal.fulfill()
        }
    }
}
