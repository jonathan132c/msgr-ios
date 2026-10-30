import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// The MSGR-7.6-IOS history suites' phone: a REAL SQLCipher database and encrypted attachment store seeded through
/// the production writers, a relay double that keeps every uploaded part's bytes, and a recording decision relay.
struct HistoryPhone {
    static let aci = "00000000-0000-4000-8000-000000000001"
    static let peer = "00000000-0000-4000-8000-000000000002"
    /// The link session started here (ms-epoch); the media cutoff is 45 days earlier.
    static let linkStart: Int64 = 1_800_000_000_000
    static var cutoff: Int64 {
        HistoryTransferRules.mediaCutoff(linkSessionStart: linkStart)
    }

    let directory: URL
    let party: ProtocolParty
    let messages: MessageStore
    let conversations: ConversationStore
    let attachments: EncryptedAttachmentStore
    let relay = RecordingArchiveRelay()
    let delivery = RecordingKeyDelivery()
    let newDevice = PrivateKey.generate()
    let binding = HistoryTransferEnvelope.Binding(aci: aci, deviceId: 2, linkCode: "L")

    init(directory: URL) throws {
        self.directory = directory
        party = try ProtocolFixture.party(name: "phone", in: directory)
        messages = MessageStore(database: party.database)
        conversations = ConversationStore(database: party.database)
        attachments = EncryptedAttachmentStore(root: directory.appendingPathComponent("attachments", isDirectory: true))
        try conversations.insertConversation(
            NewConversation(id: "c1", kind: .direct, title: "Ana", recipientAci: Self.peer)
        )
    }

    var workDirectory: URL {
        directory.appendingPathComponent("work", isDirectory: true)
    }

    func transfer(linked: Bool = true) -> HistoryTransfer {
        transfer { _ in linked }
    }

    /// A transfer whose `GET /devices` answer is `isLinked`, read at every check.
    func transfer(isLinked: @escaping @Sendable (Int) async throws -> Bool) -> HistoryTransfer {
        let work = workDirectory
        return HistoryTransfer(
            messages: messages,
            attachments: attachments,
            uploader: relay,
            delivery: delivery,
            isLinked: isLinked,
            workDirectory: { work.appendingPathComponent($0, isDirectory: true) }
        )
    }

    func session(archiveKey: Data = AttachmentCipher.generateKey()) -> HistoryTransferSession {
        HistoryTransferSession(binding: binding, createdAt: Self.linkStart, archiveKey: archiveKey)
    }

    /// An incoming text at `timestamp`.
    @discardableResult
    func text(_ body: String, at timestamp: Int64) throws -> String {
        let id = UUID().uuidString.lowercased()
        try conversations.insertMessage(
            NewMessage(id: id, conversationID: "c1", timestamp: timestamp, body: body, senderAci: Self.peer)
        )
        return id
    }

    /// An outgoing file message at `timestamp` whose plaintext `bytes` sit sealed in the encrypted store.
    @discardableResult
    func media(
        _ bytes: Data,
        at timestamp: Int64,
        viewOnce: Bool = false,
        state: AttachmentState = .stored
    ) throws -> String {
        var file: AttachmentLocalFile?
        if state == .stored {
            file = try attachments.storeOutgoing(plaintext: bytes)
        }
        return try messages.insertOutgoingAttachment(
            conversationID: "c1",
            body: nil,
            attachments: [
                NewAttachment(
                    remoteID: nil,
                    contentType: "application/octet-stream",
                    fileName: "f.bin",
                    size: Int64(bytes.count),
                    viewOnce: viewOnce,
                    digest: Data(count: 32),
                    localFile: file,
                    state: state
                ),
            ],
            timestamp: timestamp
        )
    }

    /// What the new device receives: the decision, opened with its link-session key and its own binding.
    func receivedDecision() throws -> HistoryTransferEnvelope.Plaintext {
        let body = try XCTUnwrap(delivery.bodies.last, "a decision was relayed")
        return try XCTUnwrap(HistoryTransferEnvelope.open(body, with: newDevice, expecting: binding))
    }

    /// The new device's import: the index, the manifest and every media part, through the production reader, at the
    /// link session's start (well inside the decision's expiry).
    func imported() throws -> (manifest: HistoryArchiveManifest, media: [UInt32: Data]) {
        let archive = try XCTUnwrap(receivedDecision().archive)
        let index = try HistoryArchiveReader.index(
            XCTUnwrap(relay.object(archive.indexAttachmentId)),
            archive: archive,
            now: Self.linkStart
        )
        let manifestPart = try XCTUnwrap(index.parts.first { $0.index == 0 })
        let manifest = try HistoryArchiveReader.manifest(
            XCTUnwrap(relay.object(manifestPart.attachmentId)),
            part: manifestPart,
            archive: archive
        )
        var media: [UInt32: Data] = [:]
        for part in index.parts where part.index != 0 {
            media[part.index] = try HistoryArchiveReader.open(
                part: XCTUnwrap(relay.object(part.attachmentId)),
                index: part.index,
                digest: part.digest,
                archiveKey: archive.archiveKey
            )
        }
        return (manifest, media)
    }

    /// Every byte under `root`, file by file.
    static func files(under root: URL) -> [URL: Data] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [:] }
        var found: [URL: Data] = [:]
        for case let url as URL in walker {
            if let data = try? Data(contentsOf: url) {
                found[url] = data
            }
        }
        return found
    }
}

/// The relay: keeps each uploaded part's ciphertext under a fresh id; `fail(file:times:)` fails that part's next
/// uploads; `uploads(of:)` counts the successful uploads of one part file name.
final class RecordingArchiveRelay: HistoryArchiveUploading, @unchecked Sendable {
    struct Offline: Error {}

    private let lock = NSLock()
    private var objects: [String: Data] = [:]
    private var failuresLeft: [String: Int] = [:]
    private var succeeded: [String: Int] = [:]
    private var attempts = 0

    func fail(file name: String, times count: Int) {
        lock.withLock { failuresLeft[name] = count }
    }

    func uploads(of name: String) -> Int {
        lock.withLock { succeeded[name, default: 0] }
    }

    var uploadAttempts: Int {
        lock.withLock { attempts }
    }

    var storedObjects: [String: Data] {
        lock.withLock { objects }
    }

    func object(_ id: String) -> Data? {
        lock.withLock { objects[id] }
    }

    func upload(fileAt url: URL, size: Int64) async throws -> String {
        let data = try Data(contentsOf: url)
        XCTAssertEqual(Int64(data.count), size)
        let name = url.lastPathComponent
        let failing = lock.withLock {
            attempts += 1
            guard let left = failuresLeft[name], left > 0 else { return false }
            failuresLeft[name] = left - 1
            return true
        }
        if failing {
            throw Offline()
        }
        let id = UUID().uuidString.lowercased()
        lock.withLock {
            objects[id] = data
            succeeded[name, default: 0] += 1
        }
        return id
    }
}

/// Records every relayed decision envelope.
final class RecordingKeyDelivery: HistoryKeyDelivering, @unchecked Sendable {
    private let lock = NSLock()
    private var delivered: [ProvisioningEnvelopeBody] = []

    var bodies: [ProvisioningEnvelopeBody] {
        lock.withLock { delivered }
    }

    func deliver(_ body: ProvisioningEnvelopeBody) async throws {
        lock.withLock { delivered.append(body) }
    }
}
