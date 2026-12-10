import AVFoundation
import MsgrCore
import MsgrDesign
import SwiftUI
#if os(iOS)
    import PhotosUI
#endif

private typealias Style = StoryComposerStyle
private typealias Metric = MsgrStoryComposerMetric

/// MSGR-23.9-IOS: the Photo / Video canvas in the Text canvas's frame — empty, a pick button (and "Videos can be up to
/// 30 seconds" after a refused video); picked, the photo filling the canvas or the video looping MUTED, a change button
/// at the top right and the shared caption field (at most `StoryRules.maxCaptionLength` characters) at the bottom.
struct StoryComposerMediaCanvas: View {
    let model: StoryComposerModel
    @Binding var caption: String

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: Metric.canvasRadius).fill(Style.mediaCanvasFill)
            if let media = model.pickedMedia {
                preview(media)
                    .clipShape(RoundedRectangle(cornerRadius: Metric.canvasRadius))
                VStack {
                    Spacer(minLength: 0)
                    mediaErrorLine
                    captionField
                }
                pickTool(media.kind)
                if model.isLoadingMedia {
                    loadingIndicator
                }
            } else if model.isLoadingMedia {
                loadingIndicator
            } else {
                pickButton
            }
        }
        .frame(height: Metric.canvasHeight)
        .padding(.horizontal, Metric.canvasSideMargin)
        .padding(.top, Metric.canvasTop)
    }

    @ViewBuilder private func preview(_ media: StoryMedia) -> some View {
        switch (media.kind, media.content) {
        case let (.photo, .data(data)):
            StoryComposerPhoto(
                data: data,
                onDecoded: { model.photoDecoded(media) },
                onUndecodable: { model.photoUndecodable(media) }
            )
        case let (.photo, .file(url)):
            StoryPhotoStage(source: .file(url)).accessibilityIdentifier("story-composer-photo")
        case let (.video, .file(url)):
            StoryComposerVideoPreview(url: url, isMuted: model.isPreviewMuted)
        case (.video, .data):
            Color.clear
        }
    }

    private var isPhoto: Bool {
        model.tab == .photo
    }

    private var pickButton: some View {
        VStack(spacing: Metric.pickGap) {
            Button { model.beginPicking() } label: {
                VStack(spacing: Metric.pickGap) {
                    Image(systemName: isPhoto ? "photo" : "video").resizable().scaledToFit()
                        .frame(width: Metric.pickIconSize, height: Metric.pickIconSize)
                        .accessibilityHidden(true)
                    Text(isPhoto ? StoryComposerPresenter.choosePhoto : StoryComposerPresenter.chooseVideo)
                        .font(Style.pickFont)
                }
                .foregroundStyle(Style.canvasText)
                .frame(minWidth: Style.minHitTarget, minHeight: Style.minHitTarget)
                .padding(Metric.captionPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityIdentifier("story-composer-pick")
            mediaErrorLine
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "Videos can be up to 30 seconds", "Couldn't load that item…" or "Couldn't show that photo…", when set.
    @ViewBuilder private var mediaErrorLine: some View {
        if let error = model.mediaError {
            Text(error)
                .font(Style.mediaErrorFont).foregroundStyle(Style.warn)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("story-composer-media-error")
        }
    }

    /// A picked item still loading (a movie being measured and copied).
    private var loadingIndicator: some View {
        ProgressView(model.tab == .video ? StoryViewerPresenter.loadingVideo : "")
            .tint(Style.canvasText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(StoryComposerPresenter.mediaLoading)
            .accessibilityIdentifier("story-composer-media-loading")
    }

    private func pickTool(_ kind: StoryMedia.Kind) -> some View {
        Button { model.beginPicking() } label: {
            Image(systemName: kind == .photo ? "photo" : "video").resizable().scaledToFit()
                .frame(width: Metric.toolIconSize, height: Metric.toolIconSize)
                .foregroundStyle(Style.canvasText)
                .frame(width: Metric.toolSize, height: Metric.toolSize)
                .msgrPressFill(Style.toolFill, in: RoundedRectangle(cornerRadius: Metric.toolRadius))
                .frame(width: Style.minHitTarget, height: Style.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .padding(Metric.toolInset - (Style.minHitTarget - Metric.toolSize) / 2)
        .accessibilityLabel(kind == .photo ? StoryComposerPresenter.changePhoto : StoryComposerPresenter.changeVideo)
        .accessibilityIdentifier("story-composer-change-media")
    }

    private var captionField: some View {
        TextField(
            StoryComposerPresenter.captionLabel,
            text: $caption,
            prompt: Text(StoryComposerPresenter.captionPlaceholder).foregroundStyle(Style.placeholder),
            axis: .vertical
        )
        .font(Style.captionFont)
        .foregroundStyle(Style.canvasText)
        .tint(Style.canvasText)
        .textFieldStyle(.plain)
        .padding(Metric.captionPadding)
        .frame(minHeight: Style.minHitTarget)
        .background(Style.toolFill, in: RoundedRectangle(cornerRadius: Metric.captionRadius))
        .padding(Metric.captionInset)
        .accessibilityLabel(StoryComposerPresenter.captionLabel)
        .accessibilityIdentifier("story-composer-caption")
    }
}

/// The picked photo, decoded off the main actor through the bounded `StoryPhotoDecoder`, filling the canvas. Bytes the
/// decoder refuses call `onUndecodable`, so the composer never keeps a photo it cannot show; a drawn photo calls
/// `onDecoded`, which is what enables Post on the Photo tab (MSGR-11.178-IOS).
private struct StoryComposerPhoto: View {
    let data: Data
    let onDecoded: @MainActor () -> Void
    let onUndecodable: @MainActor () -> Void
    @State private var image: Image?

    var body: some View {
        // The filled photo is an overlay of a flexible clear view, so its fill size never widens the canvas.
        Color.clear
            .overlay {
                if let image {
                    image.resizable().scaledToFill()
                }
            }
            .clipped()
            .accessibilityElement()
            .accessibilityLabel(StoryComposerPresenter.pickedPhoto)
            .accessibilityValue(image == nil ? "" : StoryComposerPresenter.photoShown)
            .accessibilityIdentifier("story-composer-photo")
            .task(id: data) {
                let decoded = await Task.detached(priority: .userInitiated) { StoryPhotoDecoder.decode(data) }.value
                guard !Task.isCancelled else { return }
                guard let decoded else {
                    onUndecodable()
                    return
                }
                image = Image(decorative: decoded.image, scale: 1)
                onDecoded()
            }
    }
}

/// The picked video, looping with its sound off (`StoryComposerModel.isPreviewMuted`); the muted state is the
/// element's accessibility value, so a UI test reads the flag the player was given, not just the element.
private struct StoryComposerVideoPreview: View {
    let url: URL
    let isMuted: Bool
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var hasFrame = false

    var body: some View {
        StoryPlayerLayer(player: player) { hasFrame = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel(StoryComposerPresenter.videoPreview)
            .accessibilityValue(isMuted ? StoryComposerPresenter.videoMuted : "")
            .accessibilityIdentifier("story-composer-video-preview")
            .overlay {
                if !hasFrame {
                    ProgressView(StoryViewerPresenter.loadingVideo).tint(Style.canvasText)
                }
            }
            .task(id: url) {
                hasFrame = false
                let queue = AVQueuePlayer()
                queue.isMuted = isMuted
                looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
                player = queue
                queue.play()
            }
            .onDisappear {
                player?.pause()
                looper = nil
                player = nil
            }
    }
}

#if os(iOS)
    extension View {
        /// The Photo / Video tab's system picker (`model.isPickingMedia`): images or videos for the current tab. A
        /// photo is loaded as bytes, a video as a protected temporary copy plus its length; both go to
        /// `StoryComposerModel.pick`, which applies the 30 s rule.
        func storyComposerMediaPicker(_ model: StoryComposerModel) -> some View {
            modifier(StoryComposerMediaPicker(model: model))
        }
    }

    private struct StoryComposerMediaPicker: ViewModifier {
        @Bindable var model: StoryComposerModel
        @State private var selection: PhotosPickerItem?

        func body(content: Content) -> some View {
            content
                .photosPicker(
                    isPresented: $model.isPickingMedia,
                    selection: $selection,
                    matching: model.tab == .video ? .videos : .images
                )
                .onChange(of: selection) { _, item in
                    guard let item else { return }
                    selection = nil
                    let kind: StoryMedia.Kind = model.tab == .video ? .video : .photo
                    model.beginLoadingMedia()
                    Task {
                        switch await StoryPickedMedia.load(item, kind: kind) {
                        case let .picked(media): model.pick(media)
                        case .tooLong: model.refuseVideo()
                        case .failed: model.mediaLoadFailed()
                        }
                    }
                }
        }
    }

    /// Loads a PhotosPicker item as `StoryMedia`.
    enum StoryPickedMedia {
        enum Outcome {
            case picked(StoryMedia)
            /// A video over 30 s (or of unknown length), refused before anything was copied.
            case tooLong
            /// The transfer failed (iCloud media unavailable, a failed load).
            case failed
        }

        static func load(_ item: PhotosPickerItem, kind: StoryMedia.Kind) async -> Outcome {
            let declared = item.supportedContentTypes.first?.preferredMIMEType
            switch kind {
            case .photo:
                guard let data = try? await item.loadTransferable(type: Data.self) else { return .failed }
                return .picked(StoryMedia(kind: .photo, content: .data(data), contentType: declared ?? "image/jpeg"))
            case .video:
                guard let movie = try? await item.loadTransferable(type: StoryPickedMovie.self) else { return .failed }
                guard let url = movie.url else { return .tooLong }
                return .picked(StoryMedia(
                    kind: .video,
                    content: .file(url),
                    contentType: declared ?? "video/quicktime",
                    durationMilliseconds: movie.durationMilliseconds
                ))
            }
        }
    }

    /// A picked movie. Its length is read from the picker's own file FIRST, and only a movie the 30 s rule accepts is
    /// copied into a fresh temporary file under complete file protection (the model deletes it when the media is
    /// released); a longer one, or one without a readable length, is never copied (`url` nil).
    struct StoryPickedMovie: Transferable {
        let url: URL?
        let durationMilliseconds: Int64?

        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(contentType: .movie) { movie in
                guard let url = movie.url else { throw CocoaError(.fileNoSuchFile) }
                return SentTransferredFile(url)
            } importing: { received in
                let duration = try? await AVURLAsset(url: received.file).load(.duration)
                let length = duration.flatMap { StoryComposerModel.milliseconds(seconds: $0.seconds) }
                guard let length, StoryRules.isAcceptedVideo(milliseconds: length) else {
                    return StoryPickedMovie(url: nil, durationMilliseconds: length)
                }
                let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
                // MSGR-11.178-IOS: the copy is `.complete`-protected from creation and deleted on any failed step
                // (StoryProtectedTempCopy). It stays in the app's tmp/ rather than the attachment store's purged
                // tmp/: this module sits below MsgrProtocol in the downward-only graph and cannot reach
                // ProtectedFile or `attachmentStore.temporary`, and StoryComposeSeams is data-only. A copy a killed
                // process leaves is therefore still encrypted at rest; every refusal and release deletes it
                // (`StoryComposerModel.releaseMedia(deleting:)`).
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
                    .appendingPathExtension(ext)
                try StoryProtectedTempCopy.copy(received.file, to: copy)
                return StoryPickedMovie(url: copy, durationMilliseconds: length)
            }
        }
    }
#endif
