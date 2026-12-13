#if DEBUG
    import CryptoKit
    import Foundation
    import MsgrAPI
    import MsgrCore
    import MsgrProtocol
    import MsgrRegistration
    import MsgrSecurity
    import MsgrSettingsFeature
    import MsgrStorage
    import SwiftUI

    /// Real setup factories/coordinator over a persistent SQLCipher store, encrypted files and a dedicated test
    /// Keychain service. Only the HTTP/object server is replaced. The fixture never uses the app's real service.
    enum UITestBackupPaidFixture {
        static let argument = "-msgr-ui-test-paid-backups"
        static let ids = ["5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c", "6c1f5d2b-3a4e-4f7b-8c9d-8e2f1a3b4c5d"]
        static let plaintexts = [Data("paid-proof-first-encrypted-media".utf8), Data("paid-proof-second-media".utf8)]
        static var isActive: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains(argument)
        }

        static var mode: String {
            let args = ProcessInfo.processInfo.arguments
            guard let index = args.firstIndex(of: argument), args.indices.contains(index + 1) else { return "ready" }
            return args[index + 1]
        }

        static func makeEnvironment() -> AppEnvironment {
            do {
                guard let root = UITestLaunchMode.pinnedStoreDirectory() else {
                    throw BackupRunFailure.storeUnavailable
                }
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let keychain = MsgrKeychain(service: "com.jonathanecole.msgr.paid-proof.\(root.lastPathComponent)")
                let credential = DeviceCredential(
                    aci: "00000000-0000-4000-8000-000000000001", deviceId: 1, password: "proof"
                )
                if case .needsRegistration = CredentialStore(keychain: keychain).launchState() {
                    try CredentialStore(keychain: keychain).saveForUITests(credential: credential)
                }
                let url = root.appendingPathComponent(MsgrDatabase.fileName)
                let first = !FileManager.default.fileExists(atPath: url.path)
                let database = try MsgrDatabase.open(at: url, keychain: keychain)
                let attachments = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
                if first {
                    try PreferencesStore(database: database).writeOnboardingComplete(true)
                    try ConversationStore(database: database).ensureNoteToSelf()
                    for (index, id) in ids.enumerated() {
                        let local = try attachments.storeOutgoing(plaintext: plaintexts[index])
                        try MessageStore(database: database).insertOutgoingAttachment(
                            conversationID: ConversationStore.noteToSelfID, body: nil, attachments: [NewAttachment(
                                remoteID: id, contentType: "application/octet-stream",
                                size: Int64(plaintexts[index].count),
                                digest: Data(count: 32), localFile: local, state: .stored
                            )], timestamp: Int64(index)
                        )
                    }
                }
                let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
                let server = try PaidProofHTTP.Server(root: root, mode: mode)
                PaidProofHTTP.install(server)
                let client = server.client
                let preferences = PrivacyPreferencesCache(database: launch)
                return AppEnvironment(
                    baseURL: client.baseURL, keychain: keychain, database: launch,
                    preferences: preferences,
                    profiles: ProfileHub(database: launch, baseURL: client.baseURL, preferences: preferences),
                    attachmentStore: attachments,
                    attachmentTransport: URLSessionAttachmentTransport(session: server.session), backupAPI: client
                )
            } catch { preconditionFailure("Paid backup proof fixture could not open its isolated store") }
        }

        static var mediaPutCount: Int {
            PaidProofHTTP.current?.mediaPutCount ?? -1
        }

        static var archivePutCount: Int {
            PaidProofHTTP.current?.archivePutCount ?? -1
        }
    }

    /// Signature and length verifying stub with ciphertext and request counts retained across process restarts.
    private final class PaidProofHTTP: URLProtocol {
        final class Server: @unchecked Sendable {
            private let lock = NSLock()
            private let root: URL
            private let mode: String
            private let keys: BackupKeys
            private var lengths: [String: Int] = [:]
            private var failedOnce = false
            let host = "paid-backup-proof.test"

            init(root: URL, mode: String) throws {
                self.root = root.appendingPathComponent("objects")
                self.mode = mode
                keys = try BackupKeys(recoveryKey: PrivacySettingsFixture.recoveryKey)
                try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
            }

            var session: URLSession {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [PaidProofHTTP.self]
                return URLSession(configuration: config)
            }

            var client: MsgrClient {
                guard let url = URL(string: "https://\(host)") else { preconditionFailure("Invalid proof URL") }
                return MsgrClient(baseURL: url, session: session)
            }

            var mediaPutCount: Int {
                lock.withLock { count() }
            }

            var archivePutCount: Int {
                lock.withLock { archiveCount() }
            }

            private func count() -> Int {
                let value = try? String(contentsOf: root.appendingPathComponent("put-count"), encoding: .utf8)
                return value.flatMap(Int.init) ?? 0
            }

            private func archiveCount() -> Int {
                let value = try? String(contentsOf: root.appendingPathComponent("archive-count"), encoding: .utf8)
                return value.flatMap(Int.init) ?? 0
            }

            func answer(_ request: URLRequest) -> (Int, Data) {
                lock.withLock {
                    do { return try respond(request) } catch { return (500, Data()) }
                }
            }

            private func respond(_ request: URLRequest) throws -> (Int, Data) {
                guard let url = request.url, request.value(forHTTPHeaderField: "Authorization") == nil else {
                    return (401, Data())
                }
                let path = url.path()
                let body = request.httpBody ?? Data()
                let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
                if path == "/v1/backups/auth" {
                    let matches = (json["publicKey"] as? String) == keys.authPublicKey.base64EncodedString()
                    return (matches ? 204 : 400, Data())
                }
                if path.hasPrefix("/v1/backups/") {
                    guard try verifies(request) else { return (401, Data()) }
                    return try backupResponse(path: path, json: json)
                }
                return try objectResponse(request, url: url, body: body)
            }

            private func backupResponse(path: String, json: [String: Any]) throws -> (Int, Data) {
                if path == "/v1/backups/tier" {
                    guard let tier = json["tier"] as? String, ["free", "paid"].contains(tier) else {
                        return (400, Data())
                    }
                    if mode == "deny", tier == "paid" {
                        return (403, Data())
                    }
                    try tier.write(to: root.appendingPathComponent("tier"), atomically: true, encoding: .utf8)
                    return (200, Data("{\"tier\":\"\(tier)\"}".utf8))
                }
                guard let length = json["contentLength"] as? Int else { return (400, Data()) }
                let object: String
                let mediaID = path == "/v1/backups/media/upload-url" ? json["mediaId"] as? String : nil
                if let id = mediaID, UITestBackupPaidFixture.ids.contains(id) {
                    object = id
                } else if path == "/v1/backups/upload-url" {
                    object = "archive"
                } else {
                    return (400, Data())
                }
                lengths[object] = length
                return try (200, JSONSerialization.data(withJSONObject: [
                    "uploadUrl": "https://\(host)/objects/\(object)",
                    "uploadHeaders": ["content-length": String(length), "x-proof": "paid"],
                ]))
            }

            private func objectResponse(_ request: URLRequest, url: URL, body: Data) throws -> (Int, Data) {
                let object = url.lastPathComponent
                guard request.httpMethod == "PUT", lengths[object] == body.count,
                      request.value(forHTTPHeaderField: "content-length") == String(body.count),
                      request.value(forHTTPHeaderField: "x-proof") == "paid" else { return (400, Data()) }
                if UITestBackupPaidFixture.ids.contains(object) {
                    try String(count() + 1).write(
                        to: root.appendingPathComponent("put-count"), atomically: true, encoding: .utf8
                    )
                    if mode == "partial", object == UITestBackupPaidFixture.ids[1], !failedOnce {
                        failedOnce = true
                        return (503, Data())
                    }
                    let plaintext = try BackupArchive.open(body, key: keys.mediaKey(attachmentId: object))
                    guard let index = UITestBackupPaidFixture.ids.firstIndex(of: object),
                          plaintext == UITestBackupPaidFixture.plaintexts[index] else { return (400, Data()) }
                } else if object == "archive" {
                    guard try validatesArchive(body) else { return (400, Data()) }
                    try String(archiveCount() + 1).write(
                        to: root.appendingPathComponent("archive-count"), atomically: true, encoding: .utf8
                    )
                } else {
                    return (404, Data())
                }
                try body.write(to: root.appendingPathComponent(object), options: .atomic)
                return (200, Data())
            }

            /// A restart proof succeeds only if the new archive still opens every previously acknowledged object.
            /// The persisted tier and media files are independent of the application's upload-accounting rows.
            private func validatesArchive(_ object: Data) throws -> Bool {
                let lines = try BackupArchive.lines(ofObject: object, key: keys.archiveKey)
                var records: [BackupArchiveRecord] = []
                for line in lines {
                    guard let record = BackupArchiveRecord(line: line) else { return false }
                    records.append(record)
                }
                guard case let .header(_, tier) = records.first,
                      try tier.rawValue == String(contentsOf: root.appendingPathComponent("tier"), encoding: .utf8)
                else { return false }
                guard tier == .paid else { return true }
                let pointers = records.flatMap { record -> [ContentDocument.Attachment] in
                    if case let .message(message) = record {
                        return message.attachments
                    }
                    return []
                }
                guard pointers.count == UITestBackupPaidFixture.ids.count,
                      Set(pointers.map(\.attachmentId)) == Set(UITestBackupPaidFixture.ids) else { return false }
                for pointer in pointers {
                    guard let index = UITestBackupPaidFixture.ids.firstIndex(of: pointer.attachmentId),
                          try pointer.key == (keys.mediaKey(attachmentId: pointer.attachmentId)),
                          pointer.size == Int64(UITestBackupPaidFixture.plaintexts[index].count),
                          pointer.contentType == "application/octet-stream", !pointer.viewOnce else { return false }
                    let media = try Data(contentsOf: root.appendingPathComponent(pointer.attachmentId))
                    let plaintext = try BackupPaidMedia.open(
                        media, key: pointer.key, nonce: pointer.nonce, digest: pointer.digest
                    )
                    guard plaintext == UITestBackupPaidFixture.plaintexts[index] else { return false }
                }
                return true
            }

            private func verifies(_ request: URLRequest) throws -> Bool {
                let signatureHeader = request.value(forHTTPHeaderField: "X-Backup-Signature")
                guard request.value(forHTTPHeaderField: "X-Backup-Id") == keys.backupId.base64EncodedString(),
                      let timestamp = request.value(forHTTPHeaderField: "X-Backup-Timestamp"),
                      let ms = Int64(timestamp),
                      abs(ms - Int64(Date().timeIntervalSince1970 * 1000)) <= 300_000,
                      let signatureHeader, let signature = Data(base64Encoded: signatureHeader),
                      let url = request.url else { return false }
                let hash = SHA256.hash(data: request.httpBody ?? Data()).map { String(format: "%02x", $0) }.joined()
                let query = url.query(percentEncoded: true).map { "?" + $0 } ?? ""
                let pathAndQuery = url.path(percentEncoded: true) + query
                let canonical = "\(request.httpMethod ?? "")\n\(pathAndQuery)\n\(timestamp)\n\(hash)"
                return try keys.authPrivateKey().publicKey.verifySignature(
                    message: Data(canonical.utf8), signature: signature
                )
            }
        }

        private static let lock = NSLock()
        private nonisolated(unsafe) static var installed: Server?
        static var current: Server? {
            lock.withLock { installed }
        }

        static func install(_ server: Server) {
            lock.withLock { installed = server }
        }

        override static func canInit(with _: URLRequest) -> Bool {
            true
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let url = request.url, let server = Self.current else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
                return
            }
            var received = request
            if received.httpBody == nil, let stream = received.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 8192)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 {
                        break
                    }
                    data.append(buffer, count: count)
                }
                received.httpBody = data
            }
            let (status, body) = server.answer(received)
            guard let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: [:]
            ) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    /// Re-read on the run's own observed completion signal; no timer or fixed sleep drives the request-count proof.
    struct UITestBackupPaidProbeView: View {
        let isWorking: Bool
        var body: some View {
            let label = "\(UITestBackupPaidFixture.mediaPutCount):\(UITestBackupPaidFixture.archivePutCount)"
            Text(label)
                .font(.system(size: 1))
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityLabel(label)
                .accessibilityValue(isWorking ? "running" : "idle")
                .accessibilityIdentifier("ui-test-paid-media-put-count")
        }
    }
#endif
