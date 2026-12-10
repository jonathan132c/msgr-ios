import MsgrDesign
import SwiftUI

/// The full-screen image viewer (MSGR-5.9-IOS): a stored photo opened from its thumbnail, pinch to zoom, double tap
/// to zoom in or back to fit, drag to pan while zoomed, and a 44 pt Close. It is hosted in MsgrDesign's
/// `SecureContainer`, like the view-once viewer, so a screenshot or recording shows black while Block screenshots is
/// on (a presented cover is its own hierarchy, outside the conversation's sensitive container); the app-switcher
/// shield and the app lock stay the shell's.
///
/// It draws `ConversationModel.imageViewerContent`: a spinner while decrypting, the photo, "Couldn't load photo" with
/// Try again, or "Couldn't open attachment". The decrypted bytes live in the model, which drops them on close; ANY
/// teardown of this view (Close, the cover dismissed, the app lock replacing the tabs) calls `onClose`.
///
/// The photo element reads "Photo" with the zoom as its value ("Zoom 250%, moved"), so VoiceOver users hear the state
/// and UI tests can verify zoom, pan and reset; it also takes VoiceOver's zoom action.
struct ImageViewer: View {
    let content: ImageViewerContent
    let blockScreenshots: Bool
    let onRetry: () -> Void
    let onClose: () -> Void

    /// The zoom and pan committed by finished gestures.
    @State private var zoom = ImageZoom()
    /// The live pinch and drag, folded into `zoom` when they end.
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        SecureContainer(enabled: blockScreenshots) {
            ZStack(alignment: .topTrailing) {
                ConversationStyle.viewerBackground
                    .ignoresSafeArea()
                state
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                closeButton
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("image-viewer")
        }
        .onDisappear(perform: onClose)
    }

    @ViewBuilder
    private var state: some View {
        switch content {
        case .loading:
            PhotoProgress(label: ConversationPresenter.imageLoadingText, tint: ConversationStyle.accentTint)
                .accessibilityIdentifier("image-viewer-loading")
        case let .loaded(data):
            if let image = AttachmentImageView.image(from: data) {
                zoomable(image)
            } else {
                unavailable
            }
        case .failed:
            failed
        case .unavailable:
            unavailable
        }
    }

    private func zoomable(_ image: Image) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let shown = zoom.magnified(by: pinch, in: size).panned(by: drag, in: size)
            image
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
                .scaleEffect(shown.scale)
                .offset(shown.offset)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    withAnimation(.snappy) { zoom = zoom.toggled() }
                }
                .simultaneousGesture(pinchGesture(in: size).simultaneously(with: panGesture(in: size)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ConversationPresenter.photoText)
                .accessibilityValue(
                    ConversationPresenter.imageZoomValue(scale: Double(shown.scale), moved: shown.isMoved)
                )
                .accessibilityAddTraits(.isImage)
                .accessibilityZoomAction { action in
                    let step = action.direction == .zoomIn ? ConversationStyle.imageDoubleTapZoom
                        : 1 / ConversationStyle.imageDoubleTapZoom
                    zoom = zoom.magnified(by: step, in: size)
                }
                .accessibilityIdentifier("image-viewer-photo")
        }
    }

    private func pinchGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in
                state = value.magnification
            }
            .onEnded { value in
                zoom = zoom.magnified(by: value.magnification, in: size)
            }
    }

    private func panGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .updating($drag) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                zoom = zoom.panned(by: value.translation, in: size)
            }
    }

    private var failed: some View {
        VStack(spacing: ConversationStyle.composerGap) {
            Text(ConversationPresenter.imageLoadFailedText)
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.noticeText)
                .accessibilityIdentifier("image-viewer-failed")
            Button(action: onRetry) {
                Text(ConversationPresenter.retryTitle)
                    .font(ConversationStyle.systemActionFont)
                    .foregroundStyle(ConversationStyle.systemActionText)
                    .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityIdentifier("image-viewer-retry")
        }
    }

    private var unavailable: some View {
        Text(ConversationPresenter.unavailableText)
            .font(ConversationStyle.captionFont)
            .foregroundStyle(ConversationStyle.noticeText)
            .accessibilityIdentifier("image-viewer-unavailable")
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.iconSize, height: ConversationStyle.iconSize)
                .foregroundStyle(ConversationStyle.headerForeground)
                .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityLabel(ConversationPresenter.closeTitle)
        .accessibilityIdentifier("image-viewer-close")
        .padding(ConversationStyle.composerHorizontalPadding)
    }
}

/// The image viewer's zoom and pan as pure geometry (MSGR-5.9-IOS), so the clamping is unit-tested without a screen.
/// The scale stays within `imageMinZoom` … `imageMaxZoom` (1 = fitted); the photo pans only while zoomed, and never
/// further than its zoomed overhang, so it cannot be dragged off screen; back at fit the pan resets.
struct ImageZoom: Equatable {
    var scale: CGFloat = ConversationStyle.imageMinZoom
    var offset: CGSize = .zero

    /// Zoomed past fit (a sliver of tolerance absorbs a pinch that ends a hair above 1).
    var isZoomed: Bool {
        scale > ConversationStyle.imageMinZoom + 0.01
    }

    /// Panned away from the centre.
    var isMoved: Bool {
        offset != .zero
    }

    /// The scale times `magnification`, clamped; the pan is re-clamped to the new overhang (reset at fit).
    func magnified(by magnification: CGFloat, in size: CGSize) -> ImageZoom {
        var next = self
        next.scale = min(max(scale * magnification, ConversationStyle.imageMinZoom), ConversationStyle.imageMaxZoom)
        next.offset = next.isZoomed ? next.clamped(offset, in: size) : .zero
        return next
    }

    /// The pan moved by `translation`, clamped to the overhang; ignored at fit.
    func panned(by translation: CGSize, in size: CGSize) -> ImageZoom {
        guard isZoomed else { return self }
        var next = self
        next.offset = clamped(
            CGSize(width: offset.width + translation.width, height: offset.height + translation.height),
            in: size
        )
        return next
    }

    /// Double tap: zoomed in → back to fit and centred; at fit → `imageDoubleTapZoom`, centred.
    func toggled() -> ImageZoom {
        isZoomed ? ImageZoom() : ImageZoom(scale: ConversationStyle.imageDoubleTapZoom)
    }

    private func clamped(_ offset: CGSize, in size: CGSize) -> CGSize {
        let maxX = max((scale - 1) * size.width / 2, 0)
        let maxY = max((scale - 1) * size.height / 2, 0)
        return CGSize(width: min(max(offset.width, -maxX), maxX), height: min(max(offset.height, -maxY), maxY))
    }
}
