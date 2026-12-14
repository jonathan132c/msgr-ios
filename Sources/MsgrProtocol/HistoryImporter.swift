import Foundation
import MsgrCore
import MsgrStorage

/// What the iPad was told to import: the decision's binding and the archive reference, WITHOUT the key (the key travels
/// separately as a wipeable `OneTimeArchiveKey`).
public struct HistoryImportDecision: Equatable, Sendable {
    public let binding: HistoryTransferEnvelope.Binding
    public let archiveId: String
    public let indexAttachmentId: String
    public let indexDigest: Data
    /// ms-epoch: at or after it nothing is downloaded.
    public let expiresAt: Int64

    public init(
        binding: HistoryTransferEnvelope.Binding,
        archiveId: String,
        indexAttachmentId: String,
        indexDigest: Data,
        expiresAt: Int64
    ) {
        self.binding = binding
        self.archiveId = archiveId
        self.indexAttachmentId = indexAttachmentId
        self.indexDigest = indexDigest
        self.expiresAt = expiresAt
    }

    /// The reference inside a `transfer` decision (nil for Start fresh).
    public init?(_ plaintext: HistoryTransferEnvelope.Plaintext) {
        guard let archive = plaintext.archive else { return nil }
        self.init(
            binding: plaintext.binding,
            archiveId: archive.archiveId,
            indexAttachmentId: archive.indexAttachmentId,
            indexDigest: archive.indexDigest,
            expiresAt: archive.expiresAt
        )
    }
}

/// How one import ended. Payload-free: no case carries a key, an id, a name or a byte, and the failures are kept apart
/// on purpose — a transport failure is not tampering.
public enum HistoryImportOutcome: Equatable, Sendable {
    /// Committed: `messages` text messages and `media` files are in the store.
    case imported(messages: Int, media: Int)
    /// The phone's owner chose Start fresh: nothing was fetched or written.
    case startFresh
    /// The decision's `expiresAt` had passed (checked before any download).
    case expired
    /// A part could not be fetched (offline, 404, 5xx) — before any digest check.
    case downloadFailed
    /// Bytes arrived but their SHA-256 is not the one the decision or the index named: a transport failure, nothing
    /// was decrypted.
    case digestMismatch
    /// The digest matched but the chunked AEAD did not verify: tampering, a swapped part or the wrong key.
    case decryptFailed
    /// The decrypted documents are not the contract's or contradict the decision.
    case malformed
    /// A `history-import` marker exists: at most one import per installation.
    case alreadyImported
    /// The initial state has not landed (the store refused to write before it).
    case initialStateMissing
    /// The store could not commit.
    case storeFailed
}

/// The iPad's history importer (MSGR-32.14-IOS, docs/history-transfer.md "Consumer").
///
/// The order is the contract's: expiry (BEFORE any download), then for each part its digest, then the part key's
/// chunked AEAD, then the document, then the store.
///
/// Invariants:
/// - `now >= expiresAt` is `expired` with zero fetches.
/// - Media outside the window — older than `max(manifest.mediaCutoff, linkStartedAt - 45 days - 1 hour)` by its
///   MESSAGE's timestamp — is dropped and its part never downloaded; its text still imports.
/// - Media is re-sealed chunk by chunk straight into the encrypted attachment store (`ingest`: digest first, then
///   decrypt, then seal under a fresh per-file key): no plaintext byte is ever written to disk. Only ciphertext files
///   exist in the temporary directory, and every one is deleted on every exit.
/// - ONE store transaction (`HistoryImportStore.importHistory`); any failure imports nothing and deletes every file
///   this run ingested.
/// - The `OneTimeArchiveKey` is wiped on every exit, success or not. Nothing here logs.
public actor HistoryImporter {
    private let fetcher: any HistoryArchiveFetching
    private let attachments: EncryptedAttachmentStore
    private let store: HistoryImportStore
    private let now: @Sendable () -> Int64
    private let linkStartedAt: Int64

    /// No defaults: the live fetcher, the shared attachment store and database, the clock, and this iPad's OWN link
    /// start (ms-epoch) are all the caller's to name. `workDirectory` is where downloaded ciphertext is staged — the
    /// fetcher chooses its own location, so this importer never writes outside the store itself.
    public init(
        fetcher: any HistoryArchiveFetching,
        attachments: EncryptedAttachmentStore,
        store: HistoryImportStore,
        now: @escaping @Sendable () -> Int64,
        linkStartedAt: Int64
    ) {
        self.fetcher = fetcher
        self.attachments = attachments
        self.store = store
        self.now = now
        self.linkStartedAt = linkStartedAt
    }

    /// Imports the archive `decision` names, under `key`, and wipes `key` before returning.
    public func run(_ decision: HistoryImportDecision, key: OneTimeArchiveKey) async -> HistoryImportOutcome {
        let work = Work()
        let outcome = await perform(decision, key: key, work: work)
        key.wipe()
        for url in work.downloaded {
            try? FileManager.default.removeItem(at: url)
        }
        if case .imported = outcome {
            return outcome
        }
        for file in work.ingested {
            try? attachments.delete(fileID: file.fileID)
        }
        return outcome
    }

    /// The files one run touched, so the exit path can delete them.
    private final class Work {
        var downloaded: [URL] = []
        var ingested: [AttachmentLocalFile] = []
    }

    private func perform(
        _ decision: HistoryImportDecision,
        key: OneTimeArchiveKey,
        work: Work
    ) async -> HistoryImportOutcome {
        guard now() < decision.expiresAt else { return .expired }
        // The index, then part 0.
        let indexData: Data
        switch await read(decision.indexAttachmentId, work: work) {
        case let .success(data): indexData = data
        case let .failure(outcome): return outcome
        }
        let index: HistoryArchiveIndex
        do {
            index = try reading(key) { bytes throws(HistoryArchiveReadError) in
                try HistoryArchiveReader.index(indexData, archive: Self.archive(decision, bytes), now: now())
            }
        } catch {
            return Self.outcome(for: error)
        }
        guard let parts = HistoryImportValidation.parts(of: index), let first = parts[0] else { return .malformed }
        let manifestData: Data
        switch await read(first.attachmentId, work: work) {
        case let .success(data): manifestData = data
        case let .failure(outcome): return outcome
        }
        let manifest: HistoryArchiveManifest
        do {
            manifest = try reading(key) { bytes throws(HistoryArchiveReadError) in
                try HistoryArchiveReader.manifest(manifestData, part: first, archive: Self.archive(decision, bytes))
            }
        } catch {
            return Self.outcome(for: error)
        }
        guard HistoryImportValidation.isConsistent(manifest, decision: decision, parts: parts) else {
            return .malformed
        }
        return await commit(manifest, parts: parts, decision: decision, key: key, work: work)
    }

    /// Ingests the in-window media, builds the batch and writes it.
    private func commit(
        _ manifest: HistoryArchiveManifest,
        parts: [UInt32: HistoryArchiveIndex.Part],
        decision: HistoryImportDecision,
        key: OneTimeArchiveKey,
        work: Work
    ) async -> HistoryImportOutcome {
        let cutoff = HistoryImportValidation.effectiveCutoff(
            manifestCutoff: manifest.mediaCutoff, linkStartedAt: linkStartedAt
        )
        let timestamps = Dictionary(uniqueKeysWithValues: manifest.messages.map { ($0.id, $0.timestamp) })
        var attachmentsByMessage: [String: [NewAttachment]] = [:]
        let media = manifest.media.sorted { ($0.messageId, $0.position) < ($1.messageId, $1.position) }
        for entry in media {
            guard let timestamp = timestamps[entry.messageId],
                  HistoryTransferRules.includesMedia(messageTimestamp: timestamp, cutoff: cutoff),
                  let part = parts[entry.part]
            else { continue }
            switch await ingest(entry, part: part, key: key, work: work) {
            case let .success(attachment): attachmentsByMessage[entry.messageId, default: []].append(attachment)
            case let .failure(outcome): return outcome
            }
        }
        let batch = Self.batch(manifest, attachments: attachmentsByMessage, importedAt: now())
        do {
            switch try store.importHistory(batch, archiveId: decision.archiveId) {
            case let .imported(messages, _, unreferenced):
                for id in unreferenced {
                    try? attachments.delete(fileID: id)
                }
                return .imported(messages: messages, media: work.ingested.count - unreferenced.count)
            case .alreadyImported: return .alreadyImported
            case .initialStateMissing: return .initialStateMissing
            }
        } catch {
            return .storeFailed
        }
    }

    // MARK: - Steps

    private enum Step<Value> {
        case success(Value)
        case failure(HistoryImportOutcome)
    }

    /// Downloads `id` and reads it into memory (an index or the manifest; refused above 16 MiB).
    private func read(_ id: String, work: Work) async -> Step<Data> {
        let url: URL
        do {
            url = try await fetcher.download(attachmentId: id)
        } catch {
            return .failure(.downloadFailed)
        }
        work.downloaded.append(url)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
        guard let size, size <= HistoryImportValidation.maxDocumentBytes else { return .failure(.malformed) }
        guard let data = try? Data(contentsOf: url) else { return .failure(.downloadFailed) }
        return .success(data)
    }

    /// Downloads one media part and re-seals it into the attachment store.
    private func ingest(
        _ entry: HistoryArchiveManifest.Media,
        part: HistoryArchiveIndex.Part,
        key: OneTimeArchiveKey,
        work: Work
    ) async -> Step<NewAttachment> {
        let url: URL
        do {
            url = try await fetcher.download(attachmentId: part.attachmentId)
        } catch {
            return .failure(.downloadFailed)
        }
        work.downloaded.append(url)
        let derived: Data?? = key.withBytes { try? HistoryArchiver.partKey(archiveKey: $0, index: entry.part) }
        guard let derivedOnce = derived, let partKey = derivedOnce else { return .failure(.decryptFailed) }
        do {
            let file = try attachments.ingest(
                transportCiphertextAt: url,
                transportKey: partKey,
                transportNonce: HistoryArchiver.partNonce,
                digest: part.digest
            )
            work.ingested.append(file)
            return .success(
                NewAttachment(
                    remoteID: nil,
                    contentType: entry.contentType,
                    fileName: entry.fileName,
                    size: entry.size,
                    durationMs: entry.durationMs,
                    digest: part.digest,
                    localFile: file,
                    state: .stored
                )
            )
        } catch {
            switch error {
            case .digestMismatch: return .failure(.digestMismatch)
            case .authenticationFailed: return .failure(.decryptFailed)
            case .invalidFileID, .io: return .failure(.storeFailed)
            }
        }
    }

    // MARK: - Helpers

    /// Runs `body` with the key's bytes; a wiped key fails closed.
    private func reading<Value>(
        _ key: OneTimeArchiveKey,
        _ body: (Data) throws(HistoryArchiveReadError) -> Value
    ) throws(HistoryArchiveReadError) -> Value {
        var result: Result<Value, HistoryArchiveReadError> = .failure(.authenticationFailed)
        key.withBytes { bytes in
            do throws(HistoryArchiveReadError) {
                result = try .success(body(bytes))
            } catch {
                result = .failure(error)
            }
        }
        return try result.get()
    }

    private static func archive(_ decision: HistoryImportDecision, _ key: Data) -> HistoryTransferEnvelope.Archive {
        HistoryTransferEnvelope.Archive(
            archiveId: decision.archiveId,
            archiveKey: key,
            indexAttachmentId: decision.indexAttachmentId,
            indexDigest: decision.indexDigest,
            expiresAt: decision.expiresAt
        )
    }

    private static func outcome(for error: HistoryArchiveReadError) -> HistoryImportOutcome {
        switch error {
        case .digestMismatch: .digestMismatch
        case .authenticationFailed: .decryptFailed
        case .malformed: .malformed
        case .expired: .expired
        }
    }

    private static func batch(
        _ manifest: HistoryArchiveManifest,
        attachments: [String: [NewAttachment]],
        importedAt: Int64
    ) -> HistoryImportBatch {
        let conversations = manifest.conversations.compactMap { conversation -> HistoryImportBatch.Conversation? in
            ConversationKind(rawValue: conversation.kind).map {
                .init(id: conversation.id, kind: $0, title: conversation.title, peerAci: conversation.peerAci)
            }
        }
        let messages = manifest.messages.compactMap { message -> HistoryImportBatch.Message? in
            guard let direction = MessageDirection(rawValue: message.direction) else { return nil }
            let files = attachments[message.id] ?? []
            // A message with no text and no kept media would draw an empty bubble: nothing to import.
            guard message.body?.isEmpty == false || !files.isEmpty else { return nil }
            return .init(
                conversationID: message.conversationId, timestamp: message.timestamp, direction: direction,
                senderAci: message.senderAci, body: message.body, attachments: files
            )
        }
        return HistoryImportBatch(importedAt: importedAt, conversations: conversations, messages: messages)
    }
}
