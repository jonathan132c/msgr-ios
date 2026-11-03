import Foundation

/// MSGR-4.21-IOS: the one-time move of an existing install's store from Application Support into the App Group
/// container: `msgr.sqlite` with every SQLite sidecar (`-journal`, `-wal`, `-shm`) and the `attachments/` directory
/// (sealed files, the outbox, the decrypted-temp directory). The Keychain items stay where they are (their class is
/// `KeychainAccessibilityMigration`'s job). Nothing else in Application Support belongs to the protocol stores: the
/// credential and keys are Keychain items and the preferences are rows of the database.
///
/// Invariants (move-if-absent, source deleted only after its destination is complete):
/// - A file whose destination does not exist is renamed (atomic on the one data volume); across volumes it is copied
///   to a `.migrating` staging name, the staging file renamed into place, and only then the source removed.
/// - A file whose destination already exists was moved by an earlier run that died before removing its source: the
///   destination wins and the stale source is removed. Nothing is ever duplicated or overwritten.
/// - A directory is merged entry by entry with the same rules, then removed once empty; a directory created at the
///   destination keeps the source directory's file-protection class and backup exclusion.
/// - A run over an already-migrated tree (no source left) touches nothing, so it runs at every launch, before the
///   database is opened. A failure throws `.couldNotMigrateFiles` with every unmoved source still in place.
/// - Nothing here logs.
public struct SharedContainerMigrator: Sendable {
    /// The names moved, relative to both roots, in this order.
    public static let movedNames = [
        MsgrDatabase.fileName,
        MsgrDatabase.fileName + "-journal",
        MsgrDatabase.fileName + "-wal",
        MsgrDatabase.fileName + "-shm",
        SharedContainer.attachmentsDirectoryName,
    ]

    /// The suffix of a copy in progress (only used when a rename cannot cross volumes).
    static let stagingSuffix = ".migrating"

    public let legacyRoot: URL
    public let sharedRoot: URL

    public init(legacyRoot: URL, sharedRoot: URL) {
        self.legacyRoot = legacyRoot
        self.sharedRoot = sharedRoot
    }

    /// The app's Application Support directory (never created here), where builds before MSGR-4.21-IOS kept the store.
    public static func applicationSupport() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    /// What one run moved.
    public struct Report: Equatable, Sendable {
        /// Paths (relative to the roots) renamed or copied into the container by this run.
        public let moved: [String]
        /// Stale sources removed because an earlier run had already completed their destination.
        public let removedStale: [String]
    }

    /// Moves every legacy item into the container; see the type's invariants.
    @discardableResult
    public func migrate() throws(MsgrStorageError) -> Report {
        var report = Progress()
        do {
            try FileManager.default.createDirectory(at: sharedRoot, withIntermediateDirectories: true)
            for name in Self.movedNames {
                try move(relative: name, report: &report)
            }
        } catch {
            throw .couldNotMigrateFiles
        }
        return Report(moved: report.moved, removedStale: report.removedStale)
    }

    private struct Progress {
        var moved: [String] = []
        var removedStale: [String] = []
    }

    private func move(relative: String, report: inout Progress) throws {
        let fileManager = FileManager.default
        let source = legacyRoot.appendingPathComponent(relative)
        let destination = sharedRoot.appendingPathComponent(relative)
        let staging = URL(fileURLWithPath: destination.path + Self.stagingSuffix)
        // A copy an earlier run did not finish is never trusted: it is redone from the still-present source.
        if fileManager.fileExists(atPath: staging.path) {
            try fileManager.removeItem(at: staging)
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue {
            try mergeDirectory(relative: relative, source: source, destination: destination, report: &report)
            return
        }
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: source)
            report.removedStale.append(relative)
            return
        }
        if rename(source.path, destination.path) != 0 {
            guard errno == EXDEV else { throw CocoaError(.fileWriteUnknown) }
            try fileManager.copyItem(at: source, to: staging)
            guard rename(staging.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            try fileManager.removeItem(at: source)
        }
        report.moved.append(relative)
    }

    private func mergeDirectory(relative: String, source: URL, destination: URL, report: inout Progress) throws {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: destination.path) {
            try fileManager.createDirectory(
                at: destination,
                withIntermediateDirectories: true,
                attributes: Self.protection(of: source)
            )
            if (try? source.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var target = destination
                try target.setResourceValues(values)
            }
        }
        let children = try fileManager.contentsOfDirectory(atPath: source.path).sorted()
        for child in children {
            try move(relative: relative + "/" + child, report: &report)
        }
        if try fileManager.contentsOfDirectory(atPath: source.path).isEmpty {
            try fileManager.removeItem(at: source)
        }
    }

    /// The source directory's file-protection class, so the new directory protects its new files the same way (the
    /// attachment store's directories are `.complete`). Empty where the attribute does not exist (macOS).
    private static func protection(of url: URL) -> [FileAttributeKey: Any]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let protection = attributes[.protectionKey]
        else { return nil }
        return [.protectionKey: protection]
    }
}
