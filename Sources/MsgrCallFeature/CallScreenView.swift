import MsgrCore
import MsgrDesign
import SwiftUI

/// The foreground 1:1 call screen (MSGR-8.3-IOS voice, MSGR-8.4-IOS video), drawn from design/msgr/Call.dc.html: the
/// header with the peer name and the accent lock + "Encrypted · relayed" / "Encrypted · direct" line (plus the call
/// state or running duration), the tiles, and the pill control bar with Mute and the coral End (Accept while an
/// incoming call rings). A voice call shows the peer's initials tile and this device's "You" tile captioned "Camera
/// off"; a video call shows the remote video tile with a small draggable self-view (`CallVideoTiles`) and adds Turn
/// camera on / off and Flip camera to the bar. The artboard's group-only chrome — Copy call link, Share screen, Raise
/// hand, "+7 View everyone" — and its minimize control are not drawn (minimize is MSGR-8.6-IOS). Every value comes from
/// `CallStyle`; every control is at least 44 pt.
///
/// Registered as the sensitive `.call` screen, so it is hosted in a SecureContainer while Block screenshots is on.
public struct CallScreenView: View {
    @Bindable private var model: CallModel

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: CallModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: CallStyle.screenGap) {
            header
            tiles
            controlBar
        }
        .padding(.horizontal, CallStyle.screenInset)
        .padding(.bottom, CallStyle.screenBottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(CallStyle.screenBackground.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("call-screen")
        .msgrSensitiveScreen(.call)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(model.peerName)
                .font(CallStyle.titleFont)
                .foregroundStyle(CallStyle.headerForeground)
                .lineLimit(1)
                .accessibilityIdentifier("call-peer-name")
            HStack(spacing: CallStyle.statusGap) {
                Image(systemName: "lock")
                    .resizable()
                    .scaledToFit()
                    .frame(width: CallStyle.statusIconSize, height: CallStyle.statusIconSize)
                    .accessibilityHidden(true)
                Text(model.statusText)
                    .font(CallStyle.statusFont)
                    .accessibilityIdentifier("call-status")
            }
            .foregroundStyle(CallStyle.status)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(model.stateText(at: context.date))
                    .font(CallStyle.statusFont)
                    .foregroundStyle(CallStyle.stateText)
                    .monospacedDigit()
                    .accessibilityIdentifier("call-state")
            }
        }
        .frame(maxWidth: .infinity, minHeight: CallStyle.headerHeight, alignment: .leading)
        .padding(.horizontal, CallStyle.headerGap)
    }

    // MARK: Tiles

    @ViewBuilder
    private var tiles: some View {
        if model.isVideo {
            CallVideoTiles(model: model)
        } else {
            GeometryReader { proxy in
                let selfHeight = (proxy.size.height - CallStyle.tileGap) / 3
                VStack(spacing: CallStyle.tileGap) {
                    peerTile
                        .frame(height: proxy.size.height - CallStyle.tileGap - selfHeight)
                    selfTile
                        .frame(height: max(selfHeight, CallStyle.minHitTarget))
                }
            }
        }
    }

    private var peerTile: some View {
        let tint = CallStyle.peerTint(index: model.tintIndex)
        return CallTile(
            fill: tint.background,
            initials: model.initials,
            foreground: tint.foreground,
            caption: model.peerName
        )
        .accessibilityIdentifier("call-peer-tile")
    }

    private var selfTile: some View {
        CallTile(
            fill: CallStyle.selfTileFill,
            initials: CallPresenter.you,
            foreground: CallStyle.selfTileForeground,
            caption: model.selfCaption
        )
        .accessibilityIdentifier("call-self-tile")
    }

    // MARK: Control bar

    private var controlBar: some View {
        HStack(spacing: CallStyle.headerGap) {
            controlButton(
                systemName: model.isMuted ? "mic.slash" : "mic",
                label: model.isMuted ? CallPresenter.unmuteLabel : CallPresenter.muteLabel,
                identifier: "call-mute",
                isActive: model.isMuted
            ) {
                Task { await model.toggleMute() }
            }
            .accessibilityValue(model.isMuted ? CallPresenter.microphoneOff : CallPresenter.microphoneOn)
            .disabled(model.canAccept || model.phase == .ended)
            if model.isVideo, !model.canAccept {
                videoControls
            }
            if model.canAccept {
                controlButton(
                    systemName: "phone",
                    label: CallPresenter.acceptLabel,
                    identifier: "call-accept",
                    isActive: true
                ) {
                    Task { await model.accept() }
                }
            }
            Spacer(minLength: 0)
            Button {
                Task { await model.end() }
            } label: {
                Text(model.canAccept ? CallPresenter.declineLabel : CallPresenter.endLabel)
                    .font(CallStyle.endFont)
                    .foregroundStyle(CallStyle.endForeground)
                    .padding(.horizontal, CallStyle.endPadding)
                    .frame(minWidth: CallStyle.minHitTarget, minHeight: CallStyle.controlSize)
                    .background(
                        CallStyle.endFill,
                        in: RoundedRectangle(cornerRadius: CallStyle.controlCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.phase == .ended)
            .accessibilityIdentifier("call-end")
        }
        .padding(CallStyle.barPadding)
        .background(
            CallStyle.barFill,
            in: RoundedRectangle(cornerRadius: CallStyle.barCornerRadius, style: .continuous)
        )
    }

    /// MSGR-8.4-IOS: Turn camera on / off (the artboard's camera button) and Flip camera.
    @ViewBuilder
    private var videoControls: some View {
        controlButton(
            systemName: model.camera.isActive ? "video" : "video.slash",
            label: CallPresenter.cameraLabel(model.camera),
            identifier: "call-camera",
            isActive: false
        ) {
            Task { await model.toggleCamera() }
        }
        .accessibilityValue(CallPresenter.cameraValue(model.camera))
        .disabled(!model.canControlCamera)
        controlButton(
            systemName: "arrow.triangle.2.circlepath.camera",
            label: CallPresenter.flipLabel,
            identifier: "call-flip",
            isActive: false
        ) {
            Task { await model.flipCamera() }
        }
        .accessibilityValue(CallPresenter.facingValue(model.facing))
        .disabled(!model.canControlCamera)
    }

    private func controlButton(
        systemName: String,
        label: String,
        identifier: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .resizable()
                .scaledToFit()
                .frame(width: CallStyle.iconSize, height: CallStyle.iconSize)
                .foregroundStyle(isActive ? CallStyle.activeControlForeground : CallStyle.controlForeground)
                .frame(width: CallStyle.controlSize, height: CallStyle.controlSize)
                .background(
                    isActive ? CallStyle.activeControlFill : CallStyle.controlFill,
                    in: RoundedRectangle(cornerRadius: CallStyle.controlCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
