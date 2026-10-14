import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Opt-in interop proof against a real HTTPS relay and the Android production protocol implementation.
/// The runner supplies fresh, verified test registration sessions; no credentials are committed.
final class LiveCrossPlatformTests: XCTestCase {
    func testEncryptedExchangeWithAndroidThroughLiveRelay() async throws {
        guard let path = ProcessInfo.processInfo.environment["MSGR_LIVE_DIR"] else {
            throw XCTSkip("run the live cross-platform harness with MSGR_LIVE_DIR")
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let config = try readObject(root.appendingPathComponent("ios-session.json"))
        let baseURL = try XCTUnwrap(URL(string: XCTUnwrap(config["baseURL"])))
        XCTAssertEqual(baseURL.scheme, "https")
        let party = try ProtocolFixture.party(name: UUID().uuidString, in: root)
        let password = UUID().uuidString + UUID().uuidString
        let response = try await MsgrClient(baseURL: baseURL).register(RegistrationRequest(
            sessionId: XCTUnwrap(config["sessionId"]),
            identityKey: party.identity.publicKey.serialize(),
            registrationId: Int(party.store.localRegistrationId(context: NullContext())),
            device: .init(name: "iOS live protocol test", password: password)
        ))
        let client = MsgrClient(
            baseURL: baseURL,
            credential: DeviceCredential(aci: response.aci, deviceId: response.deviceId, password: password)
        )
        try await PreKeyManager(store: party.store, client: client).generateInitialBatch()
        try writeObject(["aci": response.aci, "password": password], root.appendingPathComponent("ios-ready.json"))
        try await exchange(root: root, party: party, client: client, aci: response.aci, deviceId: response.deviceId)
    }

    private func exchange(
        root: URL,
        party: ProtocolParty,
        client: MsgrClient,
        aci: String,
        deviceId: Int
    ) async throws {
        let peerFile = root.appendingPathComponent("android-ready.json")
        let deadline = Date().addingTimeInterval(180)
        while !FileManager.default.fileExists(atPath: peerFile.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(250))
        }
        let peer = try XCTUnwrap(readObject(peerFile)["aci"])
        let messages = MessageStore(database: party.database)
        let sender = MessageSender(store: party.store, messages: messages, client: client)
        let processor = EnvelopeProcessor(
            store: party.store, messages: messages, sender: sender,
            localAci: aci, localDeviceId: deviceId
        )
        let conversation = try ConversationStore(database: party.database).openOrCreateDirectConversation(aci: peer)
        let sentID = try await sender.sendText(conversationID: conversation, body: "ios-to-android-live")
        var received = false
        var delivered = false
        while Date() < deadline, !(received && delivered) {
            for envelope in try await client.fetchMessages().messages {
                let outcome = try await processor.process(envelope)
                if case let .storedText(messageID, receiptSent) = outcome {
                    XCTAssertEqual(receiptSent, .sent)
                    let body: String? = try MessagingFixture.column(party.database, "body", messageID: messageID)
                    XCTAssertEqual(body, "android-to-ios-live")
                    received = body == "android-to-ios-live"
                    let duplicate = try await processor.process(envelope)
                    XCTAssertEqual(duplicate, .duplicate)
                }
                try await client.acknowledgeMessage(guid: envelope.guid)
            }
            let status: String? = try MessagingFixture.column(party.database, "status", messageID: sentID)
            delivered = status == "delivered"
            if !(received && delivered) {
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        XCTAssertTrue(received, "iOS never decrypted the Android message")
        XCTAssertTrue(delivered, "iOS never processed Android's encrypted delivery receipt")
        guard received, delivered else { return }
        try writeObject(
            ["result": "passed", "transport": "HTTPS mailbox", "peer": "Android"],
            root.appendingPathComponent("ios-result.json")
        )
    }

    private func readObject(_ url: URL) throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }

    private func writeObject(_ value: [String: String], _ url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
