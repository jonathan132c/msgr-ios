import AVFoundation
import Foundation

/// MSGR-23.9-IOS: the video half of the story send path's privacy boundary. A library video carries container
/// metadata — above all `com.apple.quicktime.location.ISO6709`, where it was filmed — that `ImageMetadataStripper`
/// never sees. This re-muxes the movie with AVFoundation's passthrough export (no re-encode, frames and sound
/// untouched), writing NO asset metadata and filtering what remains through `AVMetadataItemFilter.forSharing()`
/// (location and user-identifying items dropped). Bytes that are not a movie AVFoundation can export are refused,
/// never sent as they are: the boundary fails closed. Nothing here logs.
enum VideoMetadataStripper {
    enum Failure: Error, Equatable {
        case notExportable
    }

    /// Writes `source` (a movie of `contentType`) to `destination` without its metadata. `destination` must not exist;
    /// it gets the container `contentType` names (`video/mp4` → MPEG-4, anything else QuickTime), so the declared type
    /// still matches the bytes.
    static func strip(_ source: URL, contentType: String, to destination: URL) async throws(Failure) {
        let asset = AVURLAsset(url: source, options: [AVURLAssetOverrideMIMETypeKey: contentType])
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw .notExportable
        }
        let wanted: AVFileType = contentType.lowercased() == "video/mp4" ? .mp4 : .mov
        let exported = Exported(session)
        let types = await exported.supportedTypes()
        guard types.contains(wanted) else { throw .notExportable }
        session.outputURL = destination
        session.outputFileType = wanted
        session.metadata = []
        session.metadataItemFilter = .forSharing()
        session.shouldOptimizeForNetworkUse = false
        guard await exported.run() else {
            try? FileManager.default.removeItem(at: destination)
            throw .notExportable
        }
    }

    /// The export session across its completion callback. `@unchecked Sendable`: it is configured before `run` and
    /// only read after the callback, which AVFoundation calls once.
    private final class Exported: @unchecked Sendable {
        private let session: AVAssetExportSession

        init(_ session: AVAssetExportSession) {
            self.session = session
        }

        func supportedTypes() async -> [AVFileType] {
            await withCheckedContinuation { continuation in
                session.determineCompatibleFileTypes { continuation.resume(returning: $0) }
            }
        }

        /// Runs the export; true only when it completed.
        func run() async -> Bool {
            await withCheckedContinuation { continuation in
                session.exportAsynchronously { [self] in
                    continuation.resume(returning: session.status == .completed)
                }
            }
        }
    }
}
