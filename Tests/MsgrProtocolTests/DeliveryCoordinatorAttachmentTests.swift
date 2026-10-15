import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-5.5-IOS: an incoming attachment message over the live socket asks for its download (`onAttachmentAcked`) once,
/// after it was handled and acked; a text never asks for one. That the hook follows the ack frame's send is pinned by
/// `MessageSocketTests` over a scripted connection. Waits are on the hook's and the server's own signals, never a
/// sleep.
final class DeliveryCoordinatorAttachmentTests: XCTestCase {
    private var directory: URL?
    private var server: FakeWebSocketServer?
    private var coordinator: DeliveryCoordinator?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        await coordinator?.disconnect()
        coordinator = nil
        server?.stop()
        server = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice sends Bob a file; returns the envelope Bob's server would deliver.
    private func attachmentEnvelope(_ pair: DeliveryPair, root: URL) async throws -> IncomingEnvelope {
        let payload = Data("contract".utf8)
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            pair.alice,
            id: id,
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(payload.count))
        )
        try await AttachmentFixture.sender(for: pair.alice, root: root).sendAttachment(
            conversationID: pair.conversation,
            source: OutgoingAttachmentSource(
                content: .data(payload),
                contentType: "application/pdf",
                fileName: "contract.pdf",
                durationMs: nil,
                viewOnce: false
            )
        )
        return try MessagingFixture.lastEnvelope(from: pair.alice, to: pair.bob)
    }

    func testOnlyAnAttachmentAsksForADownloadAndOnlyOnceItsAckWasSent() async throws {
        let root = try XCTUnwrap(directory)
        let pair = try await DeliveryFixture.pair(in: root)
        let text = try await DeliveryFixture.envelopes(pair, ["plain"])[0]
        let attachment = try await attachmentEnvelope(pair, root: root)
        // The text first: had it asked for a download, that request would be recorded before the attachment's.
        let frames = try [text, attachment].map(DeliveryFixture.frame)
        try pair.bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))
        let requests = Locked<[[String]]>([])
        let newTexts = Locked<[String]>([])
        let asked = expectation(description: "the download was asked for")
        let bothAcked = expectation(description: "both frames acked")
        bothAcked.expectedFulfillmentCount = 2
        let server = try FakeWebSocketServer(
            onConnect: { connection in frames.forEach { connection.send(text: $0) } },
            onText: { _, text in
                if DeliveryFixture.ackedGuid(text) != nil {
                    bothAcked.fulfill()
                }
            }
        )
        self.server = server
        let base = try await server.start()
        let coordinator = try DeliveryFixture.coordinator(
            pair.bob,
            socketBase: base,
            onNewText: { messageID in newTexts.mutate { $0.append(messageID) } },
            onAttachmentAcked: {
                // The notifications already seen: the attachment's was raised before its ack, the request after it.
                requests.mutate { $0.append(newTexts.value) }
                asked.fulfill()
            }
        )
        self.coordinator = coordinator

        await coordinator.connect()
        await fulfillment(of: [asked, bothAcked], timeout: 20)

        XCTAssertEqual(requests.value.count, 1, "a text asked for a download too")
        XCTAssertEqual(requests.value.first?.count, 2, "the download was asked for before the attachment was handled")
        XCTAssertEqual(newTexts.value.count, 2, "both messages still notify")
    }
}
