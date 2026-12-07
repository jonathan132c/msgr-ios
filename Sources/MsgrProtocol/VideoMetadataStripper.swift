import AVFoundation
import Foundation
import MsgrCore

/// MSGR-23.9-IOS: the video half of the story send path's privacy boundary. A library video carries container
/// metadata — above all `com.apple.quicktime.location.ISO6709`, where it was filmed — that `ImageMetadataStripper`
/// never sees. This re-muxes the movie's TRACKS (copied into a metadata-free composition, MSGR-31.14-IOS) with
/// AVFoundation's passthrough export (no re-encode, frames and sound untouched), writing NO asset metadata — no
/// location, no creation date — and filtering what remains through `AVMetadataItemFilter.forSharing()`. Bytes that
/// are not a movie AVFoundation can export are refused, never sent as they are: the boundary fails closed. Nothing
/// here logs.
///
/// MSGR-31.14-IOS: with `standardSize`, a clip larger than the MSGR-5.5-IOS standard video size
/// (`AttachmentLimits.maxVideoLongEdge` × `maxVideoShortEdge`, 1280 × 720 as displayed) is re-encoded with the
/// 1280 × 720 preset instead of passed through (aspect and orientation kept); a clip within it is still passed through.
/// Either way the result names the clip's measured length, so a caller without one (a camera capture) can state it.
enum VideoMetadataStripper {
    enum Failure: Error, Equatable {
        case notExportable
        /// The clip would be passed through, and its input is already over the attachment cap.
        case tooLarge
    }

    /// What a strip measured of the movie it wrote.
    struct Stripped: Equatable {
        /// The clip's length in whole milliseconds (rounded).
        let durationMs: Int64
        /// True when the clip was downscaled to the standard size (re-encoded), false when it was passed through.
        let downscaled: Bool
    }

    /// Writes `source` (a movie of `contentType`) to `destination` without its metadata. `destination` must not exist;
    /// it gets the container `contentType` names (`video/mp4` → MPEG-4, anything else QuickTime), so the declared type
    /// still matches the bytes. `standardSize` fits a larger clip within the standard video size. `inputByteCount`,
    /// when given, refuses a clip that will be passed through (not re-encoded) whose input is already over the
    /// attachment cap as `.tooLarge` BEFORE the export (MSGR-11.178-IOS's early refusal, no long re-mux for a
    /// guaranteed refusal); a clip that will be downscaled may shrink below the cap, so it is exported.
    @discardableResult
    static func strip(
        _ source: URL,
        contentType: String,
        to destination: URL,
        standardSize: Bool = false,
        inputByteCount: Int64? = nil
    ) async throws(Failure) -> Stripped {
        let asset = AVURLAsset(url: source, options: [AVURLAssetOverrideMIMETypeKey: contentType])
        // MSGR-31.14-IOS: an empty `session.metadata` keeps the SOURCE's asset metadata, and the sharing filter keeps
        // the creation date (`com.apple.quicktime.creationdate`). The export therefore reads only the asset's tracks,
        // copied into a composition that has no asset metadata of its own.
        let tracksOnly = try await composition(of: asset)
        let downscale = standardSize && tracksOnly.exceedsStandardSize
        if !downscale, let inputByteCount, !AttachmentLimits.fits(plaintextCount: inputByteCount) {
            throw .tooLarge
        }
        let preset = downscale ? AVAssetExportPreset1280x720 : AVAssetExportPresetPassthrough
        guard let session = AVAssetExportSession(asset: tracksOnly.composition, presetName: preset) else {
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
        return Stripped(durationMs: tracksOnly.durationMs, downscaled: downscale)
    }

    /// A movie's tracks in a metadata-free composition, its length and whether it is above the standard size.
    private struct TracksOnly {
        let composition: AVMutableComposition
        let durationMs: Int64
        let exceedsStandardSize: Bool
    }

    /// The movie's tracks over its whole length in a fresh composition (no asset-level metadata), each video track
    /// keeping its orientation. A source without a track or a length is not a movie: refused.
    private static func composition(of asset: AVURLAsset) async throws(Failure) -> TracksOnly {
        let composition = AVMutableComposition()
        var exceeds = false
        let duration: CMTime
        do {
            duration = try await asset.load(.duration)
            let tracks = try await asset.load(.tracks)
            guard duration.seconds > 0, !tracks.isEmpty else { throw Failure.notExportable }
            try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: asset, at: .zero)
            let sourceVideo = try await asset.loadTracks(withMediaType: .video)
            for (copied, original) in zip(composition.tracks(withMediaType: .video), sourceVideo) {
                let (size, transform) = try await original.load(.naturalSize, .preferredTransform)
                copied.preferredTransform = transform
                let shown = size.applying(transform)
                if AttachmentLimits.exceedsStandardVideoSize(width: abs(shown.width), height: abs(shown.height)) {
                    exceeds = true
                }
            }
        } catch {
            throw .notExportable
        }
        let milliseconds = (duration.seconds * 1000).rounded()
        guard milliseconds.isFinite, milliseconds >= 0 else { throw .notExportable }
        return TracksOnly(composition: composition, durationMs: Int64(milliseconds), exceedsStandardSize: exceeds)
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
