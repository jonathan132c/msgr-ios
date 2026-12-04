import Foundation

/// A photo the camera took (or the picker chose), held for review: its bytes in memory for the review screen and the
/// one protected file `CameraCaptureStore` wrote for the send step (MSGR-31.6-IOS).
public struct CameraCapture: Equatable, Sendable {
    /// The capture's file inside `CameraCaptureStore.directory`.
    public let fileURL: URL
    /// The captured bytes.
    public let data: Data
    /// A photo, or a clip (MSGR-31.14-IOS: the review plays a clip muted in a loop and asks "Discard video?").
    public var kind: CameraCaptureKind = .photo
}

/// What a capture is (MSGR-31.14-IOS). Photo until MSGR-31.4-IOS records video.
public enum CameraCaptureKind: String, Sendable {
    case photo
    case video

    /// The content type the send path declares for it (the photo is re-encoded as a JPEG whatever it was).
    public var contentType: String {
        switch self {
        case .photo: "image/jpeg"
        case .video: "video/quicktime"
        }
    }
}

/// The camera's ONLY place on disk (MSGR-31.2-IOS): an app-owned directory, `msgr-camera`, in the app's own sandboxed
/// temporary directory, with `FileProtectionType.complete` (NSFileProtectionComplete) on the directory and every file
/// and excluded from backup. A capture is never written to the photo library — no source in MsgrCameraFeature names
/// the Photos framework's write APIs (CameraPhotoLibraryTests). The file is deleted on Back (discard) and when the
/// sheet closes, and the shell sweeps the directory at every cold launch (`purge(in:)` from
/// `AppEnvironment.purgeLeftoverPlaintext`), so a capture a killed app left is removed. Nothing here logs.
public final class CameraCaptureStore: Sendable {
    /// The directory's name under the base.
    public static let directoryName = "msgr-camera"

    /// Gives an item a file-protection class (`systemProtection` in production; a recorder in tests).
    public typealias ApplyProtection = @Sendable (FileProtectionType, URL) throws -> Void

    /// The directory captures are written to.
    public let directory: URL
    private let applyProtection: ApplyProtection

    /// `base` is the app's temporary directory (tests inject their own).
    public init(
        base: URL = FileManager.default.temporaryDirectory,
        applyProtection: @escaping ApplyProtection = CameraCaptureStore.systemProtection
    ) {
        directory = Self.directory(in: base)
        self.applyProtection = applyProtection
    }

    /// The real protection step: `FileManager.setAttributes` on iOS; a no-op on macOS, which has no protection classes.
    public static let systemProtection: ApplyProtection = { protection, url in
        #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
        #endif
    }

    /// The capture directory under `base`.
    public static func directory(in base: URL) -> URL {
        base.appendingPathComponent(directoryName, isDirectory: true)
    }

    /// Writes `data` as a new protected file and returns the capture. The directory is created (and protected) first,
    /// and the file is protected before this returns; any failure deletes what was written and throws.
    public func write(_ data: Data, kind: CameraCaptureKind = .photo) throws -> CameraCapture {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try protect(directory)
        let url = directory.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
        do {
            #if os(iOS)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
            #else
                try data.write(to: url, options: .atomic)
            #endif
            try protect(url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return CameraCapture(fileURL: url, data: data, kind: kind)
    }

    /// Deletes `capture`'s file (Back from review, or the sheet closing). Never throws: a file that cannot be deleted
    /// now is swept at the next launch.
    public func discard(_ capture: CameraCapture) {
        guard capture.fileURL.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            return
        }
        try? FileManager.default.removeItem(at: capture.fileURL)
    }

    /// Deletes every capture in the directory (the sheet closing) except the `kept` ones — the captures handed to a
    /// send (MSGR-31.14-IOS), which the send deletes once it finished and keeps when its upload failed.
    public func discardAll(keeping kept: Set<URL> = []) {
        guard !kept.isEmpty else {
            Self.purge(in: directory.deletingLastPathComponent())
            return
        }
        let keptNames = Set(kept.map(\.lastPathComponent))
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keptNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Deletes the whole capture directory under `base`. Never throws — a missing directory is already clean, and
    /// what cannot be deleted is tried again next launch. Call only when no camera is open (the cold launch).
    public static func purge(in base: URL = FileManager.default.temporaryDirectory) {
        try? FileManager.default.removeItem(at: directory(in: base))
    }

    private func protect(_ url: URL) throws {
        try applyProtection(.complete, url)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }
}
