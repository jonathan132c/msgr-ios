import CoreGraphics
import MsgrDesign
import SwiftUI

/// Where a video call's draggable self-view may sit (MSGR-8.4-IOS), pure so `CallScreenRenderTests` pins it. The view
/// rests in the remote tile's top-trailing corner, `inset` from its edges; a drag moves it by the gesture's
/// translation, clamped so the whole self-view stays inside the remote tile.
public enum CallSelfViewPlacement {
    /// The offset from the resting corner after dragging `offset` by `translation`, kept inside `container`.
    public static func clamped(
        offset: CGSize,
        translation: CGSize,
        container: CGSize,
        size: CGSize,
        inset: CGFloat
    ) -> CGSize {
        // From the top-trailing rest, the view can travel left (negative x) and down (positive y) only.
        let maxLeft = -max(0, container.width - size.width - 2 * inset)
        let maxDown = max(0, container.height - size.height - 2 * inset)
        let width = min(0, max(maxLeft, offset.width + translation.width))
        let height = max(0, min(maxDown, offset.height + translation.height))
        return CGSize(width: width, height: height)
    }
}

/// A video call's tiles (MSGR-8.4-IOS): the peer's remote video tile filling the area (the injected renderer over the
/// peer's initials, captioned with the peer name), and this device's small draggable self-view in its top-trailing
/// corner — the camera preview while the camera is on, "You" captioned "Camera off" (" · muted") otherwise, in the
/// self-view's compact caption chip (`CallStyle.selfViewCaption`, so the longest caption fits whole). The
/// accessibility action `CallPresenter.moveSelfViewLabel` moves it to the opposite corner for VoiceOver users.
struct CallVideoTiles: View {
    @Bindable private var model: CallModel
    @State private var offset: CGSize = .zero
    @GestureState private var dragging: CGSize = .zero

    init(model: CallModel) {
        self.model = model
    }

    var body: some View {
        GeometryReader { proxy in
            let size = CGSize(width: CallStyle.selfViewWidth, height: CallStyle.selfViewHeight)
            let shown = CallSelfViewPlacement.clamped(
                offset: offset,
                translation: dragging,
                container: proxy.size,
                size: size,
                inset: CallStyle.selfViewInset
            )
            ZStack(alignment: .topTrailing) {
                remoteTile
                selfView
                    .frame(width: size.width, height: size.height)
                    .padding(CallStyle.selfViewInset)
                    .offset(shown)
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .updating($dragging) { value, state, _ in
                                state = value.translation
                            }
                            .onEnded { value in
                                offset = CallSelfViewPlacement.clamped(
                                    offset: offset,
                                    translation: value.translation,
                                    container: proxy.size,
                                    size: size,
                                    inset: CallStyle.selfViewInset
                                )
                            }
                    )
                    .accessibilityAction(named: CallPresenter.moveSelfViewLabel) {
                        let corner = CallSelfViewPlacement.clamped(
                            offset: .zero,
                            translation: CGSize(width: -proxy.size.width, height: proxy.size.height),
                            container: proxy.size,
                            size: size,
                            inset: CallStyle.selfViewInset
                        )
                        offset = offset == .zero ? corner : .zero
                    }
            }
        }
    }

    private var remoteTile: some View {
        let tint = CallStyle.peerTint(index: model.tintIndex)
        return CallTile(
            fill: tint.background,
            initials: model.initials,
            foreground: tint.foreground,
            caption: model.peerName,
            video: model.videoSurface?.view(for: .remote)
        )
        .accessibilityIdentifier("call-peer-tile")
        .callScreenProbe(id: "call-peer-tile", label: model.peerName)
    }

    private var selfView: some View {
        CallTile(
            fill: CallStyle.selfTileFill,
            initials: CallPresenter.you,
            foreground: CallStyle.selfTileForeground,
            caption: model.selfCaption,
            video: model.showsLocalVideo ? model.videoSurface?.view(for: .local) : nil,
            outlined: model.showsLocalVideo,
            captionLayout: CallStyle.selfViewCaption
        )
        .accessibilityIdentifier("call-self-tile")
        .callScreenProbe(id: "call-self-tile", label: model.selfCaption)
    }
}
