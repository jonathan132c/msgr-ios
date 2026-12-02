import Foundation
import MsgrProtocol
import MsgrSecurity
@testable import MsgrShareExtension
import MsgrStorage
import UniformTypeIdentifiers
import XCTest

/// A throwaway App Group container holding the app's encrypted store, as the app's first launch leaves it, and the
/// share extension opened over it through its production `ShareExtensionEnvironment.open()` (MSGR-28.4-IOS).
final class ShareExtensionFixture {
    /// The direct conversation every suite shares into.
    static let conversationID = "mara"
    static let aci = "8b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59"

    let root: URL
    let keychain = InMemoryKeychain()
    /// The app's own connection to the store (the extension opens a second one, as on a phone).
    let appDatabase: MsgrDatabase
    let parts: ShareExtensionParts
    /// Every path the attachment store gave a file-protection class, with the class.
    let protections = ProtectionLog()

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MsgrShareExtensionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        appDatabase = try MsgrDatabase.open(at: SharedContainer.databaseURL(in: root), keychain: keychain)
        try ConversationStore(database: appDatabase).insertConversation(
            NewConversation(id: Self.conversationID, kind: .direct, title: "Mara", recipientAci: Self.aci)
        )
        let root = root
        let protections = protections
        parts = try ShareExtensionEnvironment(
            containerRoot: { root },
            keychain: keychain,
            applyProtection: { protection, path in protections.record(protection, path) }
        ).open()
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    var attachmentsRoot: URL {
        SharedContainer.attachmentsURL(in: root)
    }

    var shares: PendingShareStore {
        PendingShareStore(database: appDatabase)
    }

    var attachmentStore: EncryptedAttachmentStore {
        EncryptedAttachmentStore(root: attachmentsRoot, applyProtection: { _, _ in })
    }

    /// The sealed files directly in the attachment store (never its `outbox/` or `tmp/`).
    func sealedFiles() -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: attachmentsRoot, includingPropertiesForKeys: [.isRegularFileKey]
        )) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    // MARK: Providers

    static func textProvider(_ text: String) -> NSItemProvider {
        NSItemProvider(item: text as NSString, typeIdentifier: UTType.plainText.identifier)
    }

    static func urlProvider(_ url: URL) -> NSItemProvider {
        NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier)
    }

    /// A JPEG provider over `fileURL`; `beforeHandingOver` runs inside the provider's file callback, before the file
    /// reaches the extension (a system abort landing mid-image).
    static func imageProvider(
        fileAt fileURL: URL,
        beforeHandingOver: @escaping @Sendable () -> Void = {}
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.jpeg.identifier, fileOptions: [], visibility: .all
        ) { completion in
            beforeHandingOver()
            completion(fileURL, false, nil)
            return nil
        }
        return provider
    }

    /// The committed JPEG fixture (GPS + EXIF), read via #filePath.
    static var photoURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg", isDirectory: false)
    }
}

/// The file-protection classes the attachment store applied (the macOS host has no protection attribute to read back).
final class ProtectionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: FileProtectionType] = [:]

    func record(_ protection: FileProtectionType, _ path: String) {
        lock.withLock { entries[URL(fileURLWithPath: path).resolvingSymlinksInPath().path] = protection }
    }

    func protection(of url: URL) -> FileProtectionType? {
        lock.withLock { entries[url.resolvingSymlinksInPath().path] }
    }
}

/// Set once from inside a provider callback, read by the test.
final class FlowBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ShareFlow?

    var flow: ShareFlow? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
