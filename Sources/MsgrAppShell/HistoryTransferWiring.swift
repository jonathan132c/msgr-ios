import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSettingsFeature
import MsgrStorage

/// The last completed link session (MSGR-7.6-IOS), held in MEMORY only — never on disk — between the link and the
/// owner's history decision. `take` hands it out once: one decision per link session.
final class LinkSessionSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var session: LinkSession?

    func store(_ session: LinkSession) {
        lock.withLock { self.session = session }
    }

    func take() -> LinkSession? {
        lock.withLock {
            defer { session = nil }
            return session
        }
    }
}

/// Uploads one sealed archive part through the attachment object-store routes (`POST /attachments/upload-url` for its
/// exact length, then the presigned PUT): the relay stores ciphertext only.
struct ObjectStoreArchiveUploader: HistoryArchiveUploading {
    let client: MsgrClient
    let transport: any AttachmentObjectTransport

    func upload(fileAt url: URL, size: Int64) async throws -> String {
        let target = try await client.requestAttachmentUpload(contentLength: size)
        try await transport.put(fileAt: url, to: target.url, headers: target.headers)
        return target.attachmentId
    }
}

/// Relays the sealed decision envelope to the link session's provisioning address (`PUT /provisioning/{address}`).
struct ProvisioningKeyDelivery: HistoryKeyDelivering {
    let client: MsgrClient
    let address: String

    func deliver(_ body: ProvisioningEnvelopeBody) async throws {
        try await client.sendProvisioningEnvelope(body, to: address)
    }
}

/// The Linked devices screen's history decision (MSGR-7.6-IOS) over MsgrProtocol's `HistoryTransfer`: the shared
/// encrypted database, the encrypted attachment store, the object-store upload and the provisioning relay. The
/// decision is bound to the link session `LiveDeviceLinking` recorded; with none (no link on this screen, or already
/// decided) nothing is sent. The Settings feature sees only the choice and a device id; nothing here logs, and no
/// LibSignalClient type is touched (the crypto stays in MsgrProtocol).
struct LiveHistoryTransfer: HistoryTransferring {
    let database: LaunchDatabase
    let client: MsgrClient
    let attachments: EncryptedAttachmentStore
    let transport: any AttachmentObjectTransport
    let sessions: LinkSessionSlot
    var now: @Sendable () -> Date = Date.init

    func complete(_ choice: HistoryTransferChoice, deviceId: Int) async throws(HistoryTransferError) {
        guard let link = sessions.take() else { throw .recipientUnavailable }
        let messages: MessageStore
        do {
            messages = try MessageStore(database: database.database())
        } catch {
            throw .failed
        }
        let client = client
        let outbox = attachments.outbox
        let workDirectory: @Sendable (String) -> URL = {
            outbox.appendingPathComponent("history-\($0)", isDirectory: true)
        }
        let transfer = HistoryTransfer(
            messages: messages,
            attachments: attachments,
            uploader: ObjectStoreArchiveUploader(client: client, transport: transport),
            delivery: ProvisioningKeyDelivery(client: client, address: link.address),
            isLinked: { id in try await client.listDevices().devices.contains { $0.deviceId == id } },
            workDirectory: workDirectory
        )
        let binding = HistoryTransferEnvelope.Binding(aci: link.aci, deviceId: deviceId, linkCode: link.linkCode)
        do throws(HistoryTransferFailure) {
            switch choice {
            case .transfer:
                let createdAt = Int64((now().timeIntervalSince1970 * 1000).rounded(.down))
                let session = HistoryTransferSession(binding: binding, createdAt: createdAt)
                do throws(HistoryTransferFailure) {
                    try await transfer.transfer(session, to: link.publicKey)
                } catch {
                    // The link session was taken above, so this archive id is never resumed: drop its sealed parts.
                    try? FileManager.default.removeItem(at: workDirectory(session.archiveId))
                    throw error
                }
            case .startFresh:
                try await transfer.startFresh(binding, to: link.publicKey)
            }
        } catch .recipientUnavailable {
            throw .recipientUnavailable
        } catch {
            throw .failed
        }
    }
}

#if DEBUG
    /// The DEBUG UI-test launch's history decision, only with `-msgr-ui-test-history fixture`: reaches no
    /// server, and each decision waits until `gate` is released (the probe's `ui-test-history-finish`,
    /// `UITestHistoryProbeView`) so a UI test can see the progress line, then succeeds. The same launch's
    /// device service starts with three devices and links "iPad"
    /// (`PrivacySettingsFixture.historyDeviceService`), and the probe's `ui-test-history-scan` stands in for
    /// the camera with `scannedCode`. Without the argument a UI-test launch offers no decision, as before
    /// MSGR-7.6-IOS.
    struct UITestHistoryTransfer: HistoryTransferring {
        static let argument = "-msgr-ui-test-history"
        /// What the probe "scans": a well-formed linking code for a fixture address (no device ever reads it).
        static let scannedCode = LinkingQRPayload.text(
            address: "uitesthistory",
            publicKey: Data([LinkingQRPayload.publicKeyType] + Array(repeating: 0x7B, count: 32))
        )

        var gate = UITestHistoryGate.shared

        /// Whether the launch asks for the history fixture.
        static func isActive(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return false
            }
            return arguments[index + 1] == "fixture"
        }

        static func make(arguments: [String] = ProcessInfo.processInfo.arguments) -> UITestHistoryTransfer? {
            isActive(arguments: arguments) ? UITestHistoryTransfer() : nil
        }

        func complete(_: HistoryTransferChoice, deviceId _: Int) async throws(HistoryTransferError) {
            await gate.wait()
        }
    }

    /// Holds the UI-test history decisions until `release()`; a release that comes first lets the next wait through.
    final class UITestHistoryGate: @unchecked Sendable {
        static let shared = UITestHistoryGate()

        private let lock = NSLock()
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var released = 0

        func wait() async {
            await withCheckedContinuation { continuation in
                let passes: Bool = lock.withLock {
                    guard released > 0 else {
                        waiting.append(continuation)
                        return false
                    }
                    released -= 1
                    return true
                }
                if passes {
                    continuation.resume()
                }
            }
        }

        /// Lets every waiting decision finish (or, with none waiting, the next one).
        func release() {
            let resumed: [CheckedContinuation<Void, Never>] = lock.withLock {
                defer { waiting = [] }
                if waiting.isEmpty {
                    released += 1
                }
                return waiting
            }
            for continuation in resumed {
                continuation.resume()
            }
        }
    }
#endif
