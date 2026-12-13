import AVFoundation
import CoreImage
import Foundation

/// Burns Add text's items into a clip's frames (MSGR-31.18-IOS) with an `AVVideoComposition`, ONLY when Send is tapped
/// and off the main actor, so the burned clip rides `CameraSendRequest.capture` into the shell's ONE capture send
/// pipeline, which strips its metadata and seals it — never a second pipeline.
///
/// - The text is drawn once by the shared `CameraTextRenderer` (the display font, `CameraTextLayout`'s placement) on a
///   transparent overlay the size the clip is SHOWN at (its natural size through its preferred transform), and the
///   composition's Core Image handler lays that overlay over every frame.
/// - The export reads only the clip's tracks, copied into a composition with no asset metadata (the
///   `VideoMetadataStripper` pattern), writes no metadata and filters with `forSharing()`. A composition cannot pass
///   frames through, so it re-encodes at the highest-quality preset, which keeps the recorded size: the shell's strip
///   still decides HD.
/// - The result is a NEW file in `CameraCaptureStore` (`reserveMovie` / `adoptMovie`: protected, excluded from
///   backup), marked in flight (`beginSending`); the caller ends it and deletes it once the send returned. The
///   capture's own file is never rewritten. Any failure deletes what was written and throws. Nothing here logs.
public enum CameraVideoBurner {
    /// The size `url`'s clip is shown at, or nil when it is not a movie with a video track.
    public static func displaySize(of url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: CameraCaptureKind.video.contentType])
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let loaded = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let size = shownSize(loaded.0, transform: loaded.1)
        return size.width > 0 && size.height > 0 ? size : nil
    }

    /// A clip `capture` with `texts` burned into every frame, as a new protected clip in `store`, marked in flight.
    public static func burn(
        _ capture: CameraCapture, texts: [CameraTextItem], store: CameraCaptureStore
    ) async throws(CameraEditFlattenError) -> CameraCapture {
        let destination: URL
        do {
            destination = try store.reserveMovie()
        } catch {
            throw CameraEditFlattenError.videoBurnFailed
        }
        let inFlight = CameraCapture(fileURL: destination, data: Data(), kind: capture.kind)
        store.beginSending(inFlight)
        do {
            let asset = AVURLAsset(
                url: capture.fileURL, options: [AVURLAssetOverrideMIMETypeKey: CameraCaptureKind.video.contentType]
            )
            let tracks = try await tracksOnly(asset)
            let overlay = try CameraTextRenderer.overlay(texts, size: tracks.shownSize, ink: CameraSendStyle.textInkCG)
            let videoComposition = try await composition(for: tracks.composition, overlay: overlay)
            guard let session = exportSession(
                for: tracks.composition, videoComposition: videoComposition, to: destination
            ), await Export(session).run()
            else { throw CameraEditFlattenError.videoBurnFailed }
            let seconds = if case let .video(seconds) = capture.kind {
                seconds
            } else {
                0
            }
            return try store.adoptMovie(at: destination, seconds: seconds)
        } catch {
            store.endSending(inFlight)
            try? FileManager.default.removeItem(at: destination)
            throw (error as? CameraEditFlattenError) == .fontUnavailable ? .fontUnavailable : .videoBurnFailed
        }
    }

    /// The composition that lays `overlay` (drawn at the clip's shown size) over every frame of `asset`.
    static func composition(for asset: AVAsset, overlay: CGImage) async throws -> AVMutableVideoComposition {
        let image = Overlay(CIImage(cgImage: overlay))
        return try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            let frame = request.sourceImage
            let placed = image.value.transformed(
                by: CGAffineTransform(translationX: frame.extent.minX, y: frame.extent.minY)
            )
            request.finish(with: placed.composited(over: frame).cropped(to: frame.extent), context: nil)
        }
    }

    /// The export that writes `asset` through `videoComposition` to `url`: re-encoded (a composition cannot pass
    /// frames through), QuickTime, no metadata written and the sharing filter on what remains.
    static func exportSession(
        for asset: AVAsset, videoComposition: AVVideoComposition, to url: URL
    ) -> AVAssetExportSession? {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            return nil
        }
        session.outputURL = url
        session.outputFileType = .mov
        session.videoComposition = videoComposition
        session.metadata = []
        session.metadataItemFilter = .forSharing()
        session.shouldOptimizeForNetworkUse = false
        return session
    }

    /// The clip's tracks over its whole length in a composition with no asset metadata, each video track keeping its
    /// orientation, and the size the first video track is shown at. No track or no length: not a movie.
    private static func tracksOnly(
        _ asset: AVURLAsset
    ) async throws -> (composition: AVMutableComposition, shownSize: CGSize) {
        let duration = try await asset.load(.duration)
        let sourceVideo = try await asset.loadTracks(withMediaType: .video)
        guard duration.seconds > 0, !sourceVideo.isEmpty else { throw CameraEditFlattenError.videoBurnFailed }
        let composition = AVMutableComposition()
        try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: asset, at: .zero)
        var shown = CGSize.zero
        for (copied, original) in zip(composition.tracks(withMediaType: .video), sourceVideo) {
            let (size, transform) = try await original.load(.naturalSize, .preferredTransform)
            copied.preferredTransform = transform
            if shown == .zero {
                shown = shownSize(size, transform: transform)
            }
        }
        guard shown.width > 0, shown.height > 0 else { throw CameraEditFlattenError.videoBurnFailed }
        return (composition, shown)
    }

    private static func shownSize(_ size: CGSize, transform: CGAffineTransform) -> CGSize {
        let shown = size.applying(transform)
        return CGSize(width: abs(shown.width), height: abs(shown.height))
    }

    /// The overlay across the composition's handler, which reads it from AVFoundation's render queue. `@unchecked
    /// Sendable`: a `CIImage` is immutable.
    private struct Overlay: @unchecked Sendable {
        let value: CIImage

        init(_ value: CIImage) {
            self.value = value
        }
    }

    /// The export session across its completion callback. `@unchecked Sendable`: it is configured before `run` and
    /// only read after the callback, which AVFoundation calls once.
    private final class Export: @unchecked Sendable {
        private let session: AVAssetExportSession

        init(_ session: AVAssetExportSession) {
            self.session = session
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
