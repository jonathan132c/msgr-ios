import Foundation

/// A photo the camera took (or the picker chose), or a clip it recorded (MSGR-31.4-IOS), held for review: the one
/// protected file `CameraCaptureStore` holds for the send step (MSGR-31.6-IOS), plus a photo's bytes in memory for the
/// review screen. A clip stays on disk only — a minute of video is never read into memory.
public struct CameraCapture: Equatable, Sendable {
    /// What was captured.
    public enum Kind: Equatable, Sendable {
        case photo
        /// A clip and how long it ran, in whole seconds.
        case video(seconds: Int)
    }

    /// The capture's file inside `CameraCaptureStore.directory`.
    public let fileURL: URL
    /// The captured image's bytes (empty for a clip recorded by MSGR-31.4-IOS, which stays on disk only).
    public let data: Data
    /// A photo, or a clip (MSGR-31.14-IOS: the review plays a clip muted in a loop and asks "Discard video?").
    public let kind: Kind

    public init(fileURL: URL, data: Data, kind: Kind = .photo) {
        self.fileURL = fileURL
        self.data = data
        self.kind = kind
    }
}

public extension CameraCapture.Kind {
    /// The capture's kind without a clip's length (MSGR-31.14-IOS's review and send words).
    var media: CameraCaptureKind {
        switch self {
        case .photo: .photo
        case .video: .video
        }
    }

    /// The content type the send path declares for it.
    var contentType: String {
        media.contentType
    }
}

/// What a capture is, without a clip's length (MSGR-31.14-IOS).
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

    /// The stored kind a capture written as this is (a scripted DEBUG clip has no measured length).
    var capture: CameraCapture.Kind {
        switch self {
        case .photo: .photo
        case .video: .video(seconds: 0)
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
        return CameraCapture(fileURL: url, data: data, kind: kind.capture)
    }

    /// Names the file a clip is recorded into (MSGR-31.4-IOS): a fresh `.mov` in the protected directory, which is
    /// created (and protected) first, so the recorder's file is created inside it. Nothing is written yet.
    public func reserveMovie() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try protect(directory)
        return directory.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
            .appendingPathExtension("mov")
    }

    /// Takes the finished clip at `url` (a `reserveMovie()` file) as a capture `seconds` long: protects it and excludes
    /// it from backup. A file outside the directory, or none, throws; a failed protection deletes the file.
    public func adoptMovie(at url: URL, seconds: Int) throws -> CameraCapture {
        guard url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
              FileManager.default.fileExists(atPath: url.path)
        else { throw CameraCaptureError.noClip }
        do {
            try protect(url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return CameraCapture(fileURL: url, data: Data(), kind: .video(seconds: seconds))
    }

    /// Deletes `capture`'s file (Back from review, or the sheet closing). Never throws: a file that cannot be deleted
    /// now is swept at the next launch.
    public func discard(_ capture: CameraCapture) {
        guard capture.fileURL.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            return
        }
        try? FileManager.default.removeItem(at: capture.fileURL)
    }

    /// Deletes every capture in the directory (the sheet closing) except the `kept` ones — the captures this session
    /// handed to a send (MSGR-31.14-IOS), which the send deletes once it finished and keeps when its upload failed —
    /// and except any capture a send is still reading (`beginSending`), whichever session's store handed it off: every
    /// session's store shares the one `msgr-camera` directory, and a clip is sent from its file.
    public func discardAll(keeping kept: Set<URL> = []) {
        let keptNames = Set(kept.map(\.lastPathComponent))
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keptNames.contains(file.lastPathComponent) && !Self.sending.contains(file) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Marks `capture` as read by a send in flight: no store's `discardAll` deletes it until `endSending`.
    public func beginSending(_ capture: CameraCapture) {
        Self.sending.insert(capture.fileURL)
    }

    /// The send reading `capture` returned (finished or failed); a later close sweep may delete it again.
    public func endSending(_ capture: CameraCapture) {
        Self.sending.remove(capture.fileURL)
    }

    /// The process-wide set of capture files a send is still reading.
    private static let sending = SendingCaptures()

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

/// The capture files sends in flight are reading, shared by every `CameraCaptureStore` of the process.
private final class SendingCaptures: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String: Int] = [:]

    func insert(_ url: URL) {
        lock.withLock { paths[Self.key(url), default: 0] += 1 }
    }

    func remove(_ url: URL) {
        lock.withLock {
            let key = Self.key(url)
            let count = (paths[key] ?? 0) - 1
            paths[key] = count > 0 ? count : nil
        }
    }

    func contains(_ url: URL) -> Bool {
        lock.withLock { paths[Self.key(url)] != nil }
    }

    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
