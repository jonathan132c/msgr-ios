import Foundation
import SwiftUI
#if os(iOS)
    import AVFoundation
    import UIKit
#endif

/// How the review plays a clip (MSGR-31.14-IOS): always muted, always in a loop. The player is configured from THIS
/// value and the accessibility value is read from it, so the two cannot drift apart.
struct CameraReviewPlayback: Equatable, Sendable {
    let isMuted: Bool
    let loops: Bool

    static let review = CameraReviewPlayback(isMuted: true, loops: true)

    var accessibilityValue: String {
        isMuted && loops ? CameraSendPresenter.videoPlaybackValue : ""
    }
}

#if os(iOS)
    struct CameraVideoPreview: View {
        let url: URL
        @State private var hasFrame = false

        var body: some View {
            CameraReviewPlayer(url: url) { hasFrame = $0 }
                .overlay {
                    if !hasFrame {
                        ProgressView(CameraPresenter.loadingVideo).tint(CameraStyle.ink)
                    }
                }
        }
    }

    /// The clip under review: one `AVQueuePlayer` looped by an `AVPlayerLooper`, muted, drawn by an `AVPlayerLayer`
    /// that fills the capture area. It reads only the capture's own protected file; nothing is written or logged.
    struct CameraReviewPlayer: UIViewRepresentable {
        let url: URL
        var playback: CameraReviewPlayback = .review
        let onFirstFrame: @MainActor @Sendable (Bool) -> Void

        func makeUIView(context _: Context) -> PlayerView {
            let view = PlayerView()
            let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/quicktime"])
            let item = AVPlayerItem(asset: asset)
            let player = AVQueuePlayer()
            player.isMuted = playback.isMuted
            if playback.loops {
                view.looper = AVPlayerLooper(player: player, templateItem: item)
            } else {
                player.insert(item, after: nil)
            }
            view.readiness = view.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { _, change in
                guard let ready = change.newValue else { return }
                Task { @MainActor in onFirstFrame(ready) }
            }
            view.playerLayer.player = player
            view.playerLayer.videoGravity = .resizeAspect
            player.play()
            return view
        }

        func updateUIView(_: PlayerView, context _: Context) {}

        static func dismantleUIView(_ view: PlayerView, coordinator _: ()) {
            view.playerLayer.player?.pause()
            view.looper?.disableLooping()
            view.readiness = nil
            view.looper = nil
            view.playerLayer.player = nil
        }

        final class PlayerView: UIView {
            var looper: AVPlayerLooper?
            var readiness: NSKeyValueObservation?

            override static var layerClass: AnyClass {
                AVPlayerLayer.self
            }

            var playerLayer: AVPlayerLayer {
                // The layer class above makes this cast always succeed.
                layer as? AVPlayerLayer ?? AVPlayerLayer()
            }
        }
    }
#else
    /// macOS draws no clip (`swift build` / `swift test` only).
    struct CameraVideoPreview: View {
        let url: URL

        var body: some View {
            Color.clear
        }
    }
#endif
