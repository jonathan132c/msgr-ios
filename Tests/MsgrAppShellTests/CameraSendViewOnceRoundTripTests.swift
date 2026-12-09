import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
@testable import MsgrConversationFeature
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.15-IOS AC1, end to end over the production pieces: Rose turns View once on in the review
/// (`CameraSendModel`) and sends a photo to Mara through the shell's seams (`makeCameraSendSeams` → the ONE
/// `sendCaptureToMany` pipeline) over the stubbed relay. Mara's production receive path (`EnvelopeProcessor`, then
/// `AttachmentDownloader` from the stubbed object store) stores it as a view-once photo, and the conversation's
/// `LocalConversationAttachmentAccess.openViewOnce` opens it ONCE: the second open is refused and the row reads
/// "View-once photo · opened". Rose keeps no copy ("View-once photo · sent").
@MainActor
final class CameraSendViewOnceRoundTripTests: XCTestCase {
    func testAViewOncePhotoOpensOnceOnTheReceivingSideThenReadsOpened() async throws {
        let rose = try StoryViewerShell { _ in }
        defer { rose.remove() }
        let mara = try ShellFixture()
        defer { mara.remove() }
        let maraStore = MsgrSignalProtocolStore(database: mara.database, keychain: mara.keychain)
        try await serveKeys(of: mara, store: maraStore, on: rose.fixture.server)

        let objectID = try await sendViewOnce(from: rose, to: mara)

        // Mara: the envelope the relay delivers, through the production processor.
        let messages = MessageStore(database: mara.database)
        let (maraChat, messageID) = try await receive(from: rose, by: mara, store: maraStore, messages: messages)
        let attachmentStore = EncryptedAttachmentStore(root: mara.directory.appendingPathComponent("attachments"))
        let access = LocalConversationAttachmentAccess(database: mara.launch, store: attachmentStore)
        // Not yet downloaded: nothing to open (pending — a download state, not the consumed refusal).
        await assertRefused(access, messageID: messageID, "a pending view-once photo opened")
        XCTAssertEqual(try messages.attachment(messageID: messageID, position: 0).state, .pending)

        let report = try await download(objectID, from: rose, by: mara, messages: messages, into: attachmentStore)
        XCTAssertEqual(report, AttachmentDownloadReport(stored: 1))
        let stored = try messages.attachment(messageID: messageID, position: 0)
        XCTAssertEqual(stored.state, .stored)
        let fileURL = try XCTUnwrap(stored.localFile.flatMap { attachmentStore.url(for: $0.fileID) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try Self.label(messages, conversation: maraChat, messageID: messageID), "View-once photo")

        // First open: the photo.
        let photo = try await access.openViewOnce(messageID: messageID)
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(photo as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(decoded), 1, "the first open did not return the photo")
        let opened = try messages.attachment(messageID: messageID, position: 0)
        XCTAssertEqual(opened.state, .consumed)
        XCTAssertNil(opened.localFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "the opened photo is still on disk")
        XCTAssertEqual(
            try Self.label(messages, conversation: maraChat, messageID: messageID), "View-once photo · opened"
        )

        // Second open: refused, and the row still reads opened.
        await assertRefused(access, messageID: messageID, "a view-once photo opened twice")
        XCTAssertEqual(try messages.attachment(messageID: messageID, position: 0).state, .consumed)
    }

    /// Rose turns View once on in the production review, picks Mara and sends through the shell's seams; returns the
    /// uploaded object's id. Rose keeps no copy: her row reads "View-once photo · sent".
    private func sendViewOnce(from rose: StoryViewerShell, to mara: ShellFixture) async throws -> String {
        let server = rose.fixture.server
        server.on("PUT /v1/messages/\(mara.credential.aci)", RouteResponse(status: 200, body: Data("{}".utf8)))
        let chat = UUID().uuidString.lowercased()
        try ConversationStore(database: rose.fixture.database).insertConversation(
            NewConversation(id: chat, kind: .direct, title: "Mara Okafor", recipientAci: mara.credential.aci)
        )
        let objectID = UUID().uuidString.lowercased()
        let target = try "https://\(XCTUnwrap(server.client.baseURL.host()))/objects/\(objectID)?X-Amz-Signature=a"
        server.on(
            "POST /v1/attachments/upload-url",
            .json(200, #"{"attachmentId":"\#(objectID)","uploadUrl":"\#(target)","uploadHeaders":{}}"#)
        )
        server.on("PUT /objects/\(objectID)", RouteResponse(status: 200, body: Data()))
        let credential = rose.fixture.credential
        let seams = rose.environment.makeCameraSendSeams(
            client: server.client, hdDefaults: MemoryHDDefaultMemo()
        ) { credential }
        let captures = CameraCaptureStore(base: rose.fixture.directory.appendingPathComponent("camera"))
        let review = try CameraSendModel(
            destination: .chatList, capture: captures.write(UITestCameraFixture.photo), seams: seams, store: captures,
            onBack: {}, onClose: {}, onSend: {}
        )
        await review.start()
        try review.toggle(XCTUnwrap(review.recipients.first { $0.id == chat }))
        review.toggleViewOnce()
        review.send()
        await review.sendTask?.value

        XCTAssertEqual(server.requests("POST /v1/attachments/upload-url").count, 1, "one upload")
        let sentRow = try XCTUnwrap(
            MessageStore(database: rose.fixture.database).snapshot(conversationID: chat).messages.first?
                .attachments.first
        )
        XCTAssertEqual(Self.presenter.attachment(sentRow, outgoing: true).label, "View-once photo · sent")
        return objectID
    }

    /// Mara's production processor applies the envelope Rose's relay holds for her: a PENDING view-once photo.
    private func receive(
        from rose: StoryViewerShell, by mara: ShellFixture, store: MsgrSignalProtocolStore, messages: MessageStore
    ) async throws -> (conversation: String, messageID: String) {
        let roseAci = rose.fixture.credential.aci
        let envelope = try relayed(from: rose.fixture.server, to: mara, sourceAci: roseAci)
        let conversation = try ConversationStore(database: mara.database).openOrCreateDirectConversation(aci: roseAci)
        mara.server.on("PUT /v1/messages/\(roseAci)", RouteResponse(status: 204, body: Data()))
        let processor = EnvelopeProcessor(
            store: store, messages: messages,
            sender: MessageSender(store: store, messages: messages, client: mara.server.client),
            localAci: mara.credential.aci, localDeviceId: mara.credential.deviceId
        )
        guard case let .storedAttachment(messageID, _) = try await processor.process(envelope) else {
            XCTFail("Mara did not store an attachment")
            throw MsgrStorageError.writeFailed
        }
        let received = try XCTUnwrap(messages.attachments(messageID: messageID).first)
        XCTAssertTrue(received.viewOnce, "the photo arrived as an ordinary photo, not view once")
        XCTAssertEqual(received.state, .pending)
        return (conversation, messageID)
    }

    /// Mara's `AttachmentDownloader` fetches the ciphertext Rose uploaded from the stubbed object store.
    private func download(
        _ objectID: String, from rose: StoryViewerShell, by mara: ShellFixture, messages: MessageStore,
        into store: EncryptedAttachmentStore
    ) async throws -> AttachmentDownloadReport {
        let ciphertext = try XCTUnwrap(rose.fixture.server.requests("PUT /objects/\(objectID)").first?.httpBody)
        let host = try XCTUnwrap(mara.server.client.baseURL.host())
        mara.server.on(
            "GET /v1/attachments/\(objectID)/download-url",
            .json(200, #"{"downloadUrl":"https://\#(host)/objects/\#(objectID)?X-Amz-Signature=d"}"#)
        )
        mara.server.on("GET /objects/\(objectID)", RouteResponse(status: 200, body: ciphertext))
        let session = Self.stubSession()
        defer { session.invalidateAndCancel() }
        return await AttachmentDownloader(
            messages: messages, client: mara.server.client,
            transport: URLSessionAttachmentTransport(session: session), store: store
        ).downloadPending()
    }

    private static let presenter = ConversationPresenter(
        calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX"), tintCount: 5
    )

    /// What Mara's bubble reads for `messageID` (the conversation screen's presenter over her stored snapshot).
    private static func label(_ messages: MessageStore, conversation: String, messageID: String) throws -> String? {
        let message = try messages.snapshot(conversationID: conversation).messages.first { $0.id == messageID }
        return message?.attachments.first.map { presenter.attachment($0, outgoing: false).label }
    }

    private func assertRefused(
        _ access: LocalConversationAttachmentAccess, messageID: String, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await access.openViewOnce(messageID: messageID)
            XCTFail(message, file: file, line: line)
        } catch {
            guard case LocalConversationAttachmentAccess.AccessError.unavailable = error else {
                return XCTFail("unexpected \(error)", file: file, line: line)
            }
        }
    }

    /// The envelope Rose's relay would hand Mara: Rose's last 1:1 batch to her, for her device.
    private func relayed(
        from server: RouteStubURLProtocol.Server, to mara: ShellFixture, sourceAci: String
    ) throws -> IncomingEnvelope {
        let body = try XCTUnwrap(server.requests("PUT /v1/messages/\(mara.credential.aci)").last?.httpBody)
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: body)
        let message = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == mara.credential.deviceId })
        return IncomingEnvelope(
            guid: UUID().uuidString.lowercased(), type: message.type, sourceAci: sourceAci, sourceDeviceId: 1,
            timestamp: Int64(Date().timeIntervalSince1970 * 1000), content: message.content
        )
    }

    /// Publishes `party`'s real prekeys and serves them as its bundle on `server`.
    private func serveKeys(
        of party: ShellFixture, store: MsgrSignalProtocolStore, on server: RouteStubURLProtocol.Server
    ) async throws {
        party.server.on("PUT /v1/keys", RouteResponse(status: 204, body: Data()))
        try await PreKeyManager(store: store, client: party.server.client).generateInitialBatch()
        let upload = try MsgrWire.makeDecoder().decode(
            PreKeyUpload.self, from: XCTUnwrap(party.server.requests("PUT /v1/keys").last?.httpBody)
        )
        let bundle = PreKeyBundle(identityKey: upload.identityKey, devices: [
            PreKeyBundle.Device(
                deviceId: party.credential.deviceId,
                registrationId: 4711,
                signedPreKey: upload.signedPreKey,
                preKey: upload.oneTimePreKeys.first,
                pqPreKey: upload.pqOneTimePreKeys.first ?? upload.pqLastResortPreKey
            ),
        ])
        let body = try MsgrWire.makeEncoder().encode(bundle)
        server.on("GET /v1/keys/\(party.credential.aci)/*", RouteResponse(status: 200, body: body))
    }

    private static func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}
