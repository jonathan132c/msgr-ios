import AVFoundation
import MsgrDesign
import MsgrStorage
import SwiftUI
#if canImport(UIKit)
    import UIKit
#else
    import AppKit
#endif

/// The story itself (over its background, drawn by the view): a text story's centred text (plus its caption and link
/// chip), a decrypted photo aspect-fit, or a video through AVPlayer — or "Couldn't load this story". Only the link chip
/// takes touches; the touch layer underneath gets every other one. The content is ONE
/// accessibility element labelled with the story's text (or Photo / Video plus the caption) whose Previous story /
/// Next story actions move like the taps.
struct StoryViewerStage: View {
    let model: StoryViewerModel
    let onLink: (URL) -> Void

    var body: some View {
        ZStack {
            if let item = model.current {
                VStack(spacing: StoryViewerStyle.captionGap) {
                    visual(item)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            StoryViewerPresenter.stageLabel(item, kind: model.kind(of: item), media: model.media)
                        )
                        .accessibilityAction(named: StoryViewerPresenter.previousStory) { model.previous() }
                        .accessibilityAction(named: StoryViewerPresenter.nextStory) { model.next() }
                        .accessibilityIdentifier("story-viewer-stage")
                    if let url = StoryViewerPresenter.link(item) {
                        linkChip(url)
                    }
                }
                .padding(.horizontal, model.kind(of: item) == .text ? StoryViewerStyle.textInset : 0)
            } else {
                ProgressView().tint(StoryViewerStyle.chrome).allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func visual(_ item: StoryViewerItem) -> some View {
        switch model.kind(of: item) {
        case .text:
            VStack(spacing: StoryViewerStyle.captionGap) {
                Text(item.body ?? "")
                    .font(StoryViewerStyle.storyFont(item.font))
                    .tracking(StoryViewerStyle.displayTracking)
                    .lineSpacing(StoryViewerStyle.displayLineSpacing)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(StoryViewerStyle.displayMinimumScale)
                caption(item)
            }
        case .photo, .video:
            VStack(spacing: StoryViewerStyle.captionGap) {
                media(item)
                caption(item)
            }
        }
    }

    @ViewBuilder private func media(_ item: StoryViewerItem) -> some View {
        switch model.media {
        case .none, .loading:
            ProgressView(model.kind(of: item) == .video ? StoryViewerPresenter.loadingVideo : "")
                .tint(StoryViewerStyle.chrome)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            Text(StoryViewerPresenter.loadFailed)
                .font(StoryViewerStyle.captionFont)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("story-viewer-load-failed")
        case let .ready(url):
            if model.kind(of: item) == .video {
                StoryVideoStage(url: url, model: model)
            } else {
                StoryPhotoStage(source: .file(url))
            }
        case let .localPhoto(data):
            StoryPhotoStage(source: .data(data))
        }
    }

    @ViewBuilder private func caption(_ item: StoryViewerItem) -> some View {
        if let caption = item.caption, !caption.isEmpty {
            Text(caption)
                .font(StoryViewerStyle.captionFont)
                .opacity(StoryViewerStyle.captionOpacity)
                .multilineTextAlignment(.center)
                .padding(.horizontal, StoryViewerStyle.textInset)
        }
    }

    private func linkChip(_ url: URL) -> some View {
        Button { onLink(url) } label: {
            Label(url.host() ?? url.absoluteString, systemImage: "link")
                .font(StoryViewerStyle.captionFont)
                .padding(.horizontal, StoryViewerStyle.linkChipPadding)
                .frame(minHeight: StoryViewerStyle.linkChipHeight)
                .msgrPressFill(StoryViewerStyle.linkChipFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier("story-viewer-link")
    }
}

/// A story photo decoded off the main actor and drawn aspect-fit.
struct StoryPhotoStage: View {
    let source: StoryMedia.Content
    @State private var image: Image?
    @State private var decodeFailed = false

    var body: some View {
        Group {
            if let image {
                image.resizable().scaledToFit()
            } else if decodeFailed {
                Text(StoryViewerPresenter.loadFailed).font(StoryViewerStyle.captionFont)
            } else {
                ProgressView().tint(StoryViewerStyle.chrome)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: source) {
            image = nil
            decodeFailed = false
            let decoded = await Task.detached(priority: .userInitiated) {
                switch source {
                case let .data(data): StoryPhotoDecoder.decode(data)
                case let .file(url): StoryPhotoDecoder.decode(url)
                }
            }.value
            guard !Task.isCancelled else { return }
            image = decoded.map { Image(decorative: $0.image, scale: 1) }
            decodeFailed = decoded == nil
        }
    }
}

/// A video story through AVPlayer, with sound: it plays while the story runs, pauses with it, and reports its length
/// so the bar fills over the video's duration.
struct StoryVideoStage: View {
    let url: URL
    let model: StoryViewerModel
    @State private var player: AVPlayer?
    @State private var hasFrame = false

    var body: some View {
        StoryPlayerLayer(player: player) { hasFrame = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if !hasFrame {
                    ProgressView(StoryViewerPresenter.loadingVideo).tint(StoryViewerStyle.chrome)
                }
            }
            .task(id: url) {
                hasFrame = false
                let player = AVPlayer(url: url)
                player.isMuted = false
                self.player = player
                sync(player)
                let asset = AVURLAsset(url: url)
                if let duration = try? await asset.load(.duration), duration.seconds.isFinite {
                    guard !Task.isCancelled else { return }
                    model.reportVideoDuration(milliseconds: Int64(duration.seconds * 1000))
                }
            }
            .onChange(of: model.isRunning) { _, _ in
                if let player {
                    sync(player)
                }
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
    }

    private func sync(_ player: AVPlayer) {
        if model.isRunning {
            player.play()
        } else {
            player.pause()
        }
        model.reportVideoPlayback(rate: player.rate, isMuted: player.isMuted)
    }
}

#if canImport(UIKit)
    /// An `AVPlayerLayer` without playback controls: the story's bar and gestures are the controls.
    struct StoryPlayerLayer: UIViewRepresentable {
        let player: AVPlayer?
        var onFirstFrame: @MainActor @Sendable (Bool) -> Void = { _ in }

        func makeUIView(context _: Context) -> PlayerView {
            let view = PlayerView()
            view.playerLayer.videoGravity = .resizeAspect
            view.readiness = view.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { _, change in
                guard let ready = change.newValue else { return }
                Task { @MainActor in onFirstFrame(ready) }
            }
            return view
        }

        func updateUIView(_ view: PlayerView, context _: Context) {
            if view.playerLayer.player !== player {
                view.playerLayer.player = player
            }
        }

        final class PlayerView: UIView {
            var readiness: NSKeyValueObservation?
            override static var layerClass: AnyClass {
                AVPlayerLayer.self
            }

            var playerLayer: AVPlayerLayer {
                guard let layer = layer as? AVPlayerLayer else {
                    preconditionFailure("PlayerView's layer is an AVPlayerLayer")
                }
                return layer
            }
        }
    }
#else
    /// An `AVPlayerLayer` without playback controls (macOS hosts it for `swift test`).
    struct StoryPlayerLayer: NSViewRepresentable {
        let player: AVPlayer?
        var onFirstFrame: @MainActor @Sendable (Bool) -> Void = { _ in }

        func makeNSView(context _: Context) -> NSView {
            let view = NSView()
            view.wantsLayer = true
            view.layer = AVPlayerLayer()
            return view
        }

        func updateNSView(_ view: NSView, context _: Context) {
            (view.layer as? AVPlayerLayer)?.player = player
            (view.layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
        }
    }
#endif
