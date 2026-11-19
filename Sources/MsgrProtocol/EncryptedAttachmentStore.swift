import Foundation
import MsgrStorage

/// Why the attachment store could not do something. Payload-free.
public enum AttachmentStoreError: Error, Equatable, Sendable {
    /// The downloaded ciphertext's SHA-256 is not the digest the sender named; nothing was decrypted.
    case digestMismatch
    /// A chunk did not verify under the key (tampered, truncated, or the wrong key); nothing was kept.
    case authenticationFailed
    /// A file name that is not one of the store's UUIDs.
    case invalidFileID
    /// The file is missing, or could not be read, written or protected.
    case io
}

/// The encrypted attachment store (MSGR-5.5-IOS): `attachments/<uuid>` files in the App Group container
/// (MSGR-4.21-IOS), each sealed with `AttachmentCipher` under its OWN random key and base nonce, which live only in the
/// `attachments` row of the SQLCipher database (`AttachmentLocalFile`) — never next to the file, never in the Keychain
/// or a backup.
///
/// Invariants:
/// - Every file and directory it creates gets `FileProtectionType.complete` (iOS) and `isExcludedFromBackup`, before
///   any byte is written to a file.
/// - `ingest` VERIFIES the SHA-256 of the downloaded transport ciphertext BEFORE decrypting anything, then decrypts it
///   chunk by chunk and re-seals each chunk straight into the store file under the new per-file key: plaintext is never
///   written to disk. A chunk that fails to verify deletes the partial file.
/// - Plaintext leaves only as memory (`read`) or as a decrypted temp file under `tmp/` with `.complete` protection
///   (`exportProtectedTemp`), which the caller deletes with `closeTemp` when the viewer closes; whatever a dead process
///   left there is deleted at the next cold launch (`purgeTemporary`).
/// - File names are server- and peer-independent UUIDs this store generates; any other name is refused, so a record can
///   never point outside the root. Nothing here logs.
public final class EncryptedAttachmentStore: Sendable {
    /// The store's directory.
    public let root: URL

    /// Gives the item at a path a file-protection class. The iOS simulator does not report a protection class back
    /// (`attributesOfItem` has no `.protectionKey` there), so app-hosted tests wrap this to see what was applied.
    public typealias ApplyProtection = @Sendable (FileProtectionType, String) throws -> Void

    private let applyProtection: ApplyProtection

    /// `root` defaults to `defaultRoot`, the App Group container's `attachments` (tests and the UI-test launch inject a
    /// temporary one).
    public init(
        root: URL = EncryptedAttachmentStore.defaultRoot,
        applyProtection: @escaping ApplyProtection = EncryptedAttachmentStore.systemProtection
    ) {
        self.root = root
        self.applyProtection = applyProtection
    }

    /// The real protection step: `FileManager.setAttributes` on iOS; a no-op where the attribute is absent (macOS).
    public static let systemProtection: ApplyProtection = { protection, path in
        #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: path)
        #endif
    }

    /// MSGR-4.21-IOS: `attachments` in the App Group container (`SharedContainer`), where the first launch after the
    /// upgrade moved the Application Support store (`SharedContainerMigrator`). Without the container — an unentitled
    /// build, which also cannot open the database (`.sharedContainerUnavailable`) — a throwaway temporary directory,
    /// never Application Support, so nothing is ever written where the extension and the migration cannot see it.
    public static var defaultRoot: URL {
        let root = (try? SharedContainer.url()) ?? FileManager.default.temporaryDirectory
        return SharedContainer.attachmentsURL(in: root)
    }

    /// Where outgoing ciphertext waits for its upload (deleted once sent).
    public var outbox: URL {
        root.appendingPathComponent("outbox", isDirectory: true)
    }

    /// Where decrypted temp files live while a viewer shows them.
    var temporary: URL {
        root.appendingPathComponent("tmp", isDirectory: true)
    }

    // MARK: - Writing

    /// Verifies the transport ciphertext at `url` against `digest`, then decrypts it under `transportKey` /
    /// `transportNonce` and re-seals it under a fresh per-file key into the store. Returns the new file and its key.
    public func ingest(
        transportCiphertextAt url: URL,
        transportKey: Data,
        transportNonce: Data,
        digest: Data
    ) throws(AttachmentStoreError) -> AttachmentLocalFile {
        let actual = try mapped { () throws(AttachmentCipherError) in try AttachmentCipher.digest(ofFileAt: url) }
        guard actual == digest else { throw .digestMismatch }
        let file = newFile()
        let destination = try prepare(file.fileID)
        do {
            var sealer = try ChunkSealer(key: file.key, nonce: file.nonce)
            let output = try ProtectedFile.create(at: destination)
            defer { try? output.close() }
            try AttachmentCipher
                .open(
                    fileAt: url,
                    key: transportKey,
                    nonce: transportNonce
                ) { chunk, last throws(AttachmentCipherError) in
                    try ProtectedFile.write(sealer.seal(chunk, final: last), to: output)
                }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw Self.storeError(error)
        }
        try protect(destination)
        return file
    }

    /// Seals `plaintext` into the store under a fresh per-file key (an outgoing attachment's local copy).
    public func storeOutgoing(plaintext: Data) throws(AttachmentStoreError) -> AttachmentLocalFile {
        let file = newFile()
        let destination = try prepare(file.fileID)
        do {
            _ = try AttachmentCipher.seal(plaintext, to: destination, key: file.key, nonce: file.nonce)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw Self.storeError(error)
        }
        try protect(destination)
        return file
    }

    /// Seals the file at `source` into the store under a fresh per-file key, streaming.
    public func storeOutgoing(fileAt source: URL) throws(AttachmentStoreError) -> AttachmentLocalFile {
        let file = newFile()
        let destination = try prepare(file.fileID)
        do {
            _ = try AttachmentCipher.seal(fileAt: source, to: destination, key: file.key, nonce: file.nonce)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw Self.storeError(error)
        }
        try protect(destination)
        return file
    }

    // MARK: - Reading

    /// The plaintext of `file`, in memory.
    public func read(_ file: AttachmentLocalFile) throws(AttachmentStoreError) -> Data {
        let url = try location(of: file.fileID)
        var plaintext = Data()
        try mapped { () throws(AttachmentCipherError) in
            try AttachmentCipher.open(fileAt: url, key: file.key, nonce: file.nonce) { chunk, _ in
                plaintext.append(chunk)
            }
        }
        return plaintext
    }

    /// Decrypts `file` into a protected temp file (named `fileName`'s extension, for Quick Look) and returns it. The
    /// caller deletes it with `closeTemp` when its viewer closes.
    public func exportProtectedTemp(
        _ file: AttachmentLocalFile,
        fileName: String?
    ) throws(AttachmentStoreError) -> URL {
        let source = try location(of: file.fileID)
        let ext = fileName.map { ($0 as NSString).pathExtension } ?? ""
        let name = UUID().uuidString.lowercased() + (ext.isEmpty ? "" : ".\(ext)")
        try prepareDirectory(temporary)
        let url = temporary.appendingPathComponent(name, isDirectory: false)
        do {
            let output = try ProtectedFile.create(at: url)
            defer { try? output.close() }
            try AttachmentCipher
                .open(fileAt: source, key: file.key, nonce: file.nonce) { chunk, _ throws(AttachmentCipherError) in
                    try ProtectedFile.write(chunk, to: output)
                }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw Self.storeError(error)
        }
        try protect(url)
        return url
    }

    /// Deletes a temp file `exportProtectedTemp` made. Ignores anything outside the store's `tmp/`.
    public func closeTemp(_ url: URL) {
        guard url.deletingLastPathComponent().standardizedFileURL == temporary.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes every decrypted temp file under `tmp/`, including those a crash, kill or jetsam left behind while a
    /// viewer was open (only `closeTemp` deletes one otherwise, and iOS never purges the container). The shell
    /// calls it at cold launch and again after migrating legacy attachments (MSGR-11.86-IOS), before any viewer
    /// exists; the next `exportProtectedTemp` recreates the directory. Sealed files are untouched.
    public func purgeTemporary() {
        try? FileManager.default.removeItem(at: temporary)
    }

    /// Deletes `fileID`'s file. Succeeds when it is already gone.
    public func delete(fileID: String) throws(AttachmentStoreError) {
        guard let url = url(for: fileID) else { throw .invalidFileID }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw .io
        }
    }

    /// The ids of the sealed files directly in the root (never `outbox/` or `tmp/`, never a name that is not one of
    /// this store's lowercase UUIDs) last modified before `cutoff` (MSGR-11.25-IOS): the candidates of the shell's
    /// orphan sweep. A file still being written keeps moving its modification date forward, so a cutoff in the past
    /// never lists it. An unreadable root lists nothing.
    public func sealedFileIDs(modifiedBefore cutoff: Date) -> [String] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries.compactMap { entry -> String? in
            let name = entry.lastPathComponent
            guard url(for: name)?.lastPathComponent == name,
                  let values = try? entry.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff
            else { return nil }
            return name
        }
        .sorted()
    }

    /// The file's URL inside the root, or nil for a name that is not a UUID.
    public func url(for fileID: String) -> URL? {
        guard let id = UUID(uuidString: fileID) else { return nil }
        return root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: false)
    }

    // MARK: - Helpers

    private func newFile() -> AttachmentLocalFile {
        AttachmentLocalFile(
            fileID: UUID().uuidString.lowercased(),
            key: AttachmentCipher.generateKey(),
            nonce: AttachmentCipher.generateNonce()
        )
    }

    private func location(of fileID: String) throws(AttachmentStoreError) -> URL {
        guard let url = url(for: fileID) else { throw .invalidFileID }
        guard FileManager.default.fileExists(atPath: url.path) else { throw .io }
        return url
    }

    /// The URL for `fileID`, with the protected root in place.
    private func prepare(_ fileID: String) throws(AttachmentStoreError) -> URL {
        guard let url = url(for: fileID) else { throw .invalidFileID }
        try prepareDirectory(root)
        return url
    }

    /// Creates `directory` when absent and (re)applies protection and backup exclusion to it.
    func prepareDirectory(_ directory: URL) throws(AttachmentStoreError) {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: ProtectedFile.attributes
            )
        } catch {
            throw .io
        }
        try protect(directory)
    }

    /// `.complete` protection (iOS) and `isExcludedFromBackup` on `url`.
    func protect(_ url: URL) throws(AttachmentStoreError) {
        do {
            try applyProtection(.complete, url.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = url
            try target.setResourceValues(values)
        } catch {
            throw .io
        }
    }

    private func mapped<T>(_ body: () throws(AttachmentCipherError) -> T) throws(AttachmentStoreError) -> T {
        do {
            return try body()
        } catch {
            throw Self.storeError(error)
        }
    }

    static func storeError(_ error: any Error) -> AttachmentStoreError {
        switch error as? AttachmentCipherError {
        case .authenticationFailed, .invalidKey, .invalidNonce, .tooLarge: .authenticationFailed
        case .digestMismatch: .digestMismatch
        case .io, nil: .io
        }
    }
}
