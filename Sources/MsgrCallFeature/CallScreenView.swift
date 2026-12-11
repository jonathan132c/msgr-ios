import MsgrCore
import MsgrDesign
import SwiftUI

/// The foreground 1:1 call screen (MSGR-8.3-IOS voice, MSGR-8.4-IOS video), drawn from design/msgr/Call.dc.html: the
/// header with the peer name and the accent lock + "Encrypted · relayed" / "Encrypted · direct" line (plus the call
/// state or running duration), the tiles, and the pill control bar with Mute and the coral End (Accept while an
/// incoming call rings). A voice call shows the peer's initials tile and this device's "You" tile captioned "Camera
/// off"; a video call shows the remote video tile with a small draggable self-view (`CallVideoTiles`) and adds Turn
/// camera on / off and Flip camera to the bar. The artboard's group-only chrome — Copy call link, Share screen, Raise
/// hand, "+7 View everyone" — are not drawn; its 44 pt chevron-down Minimize call (MSGR-8.6-IOS) leads the header.
/// Every value comes from `CallStyle`; every control is at least 44 pt.
///
/// MSGR-32.9-IOS: at regular horizontal width (an iPad, an unfolded iPhone Duo) it draws `CallRegularScreen`
/// (design/msgr/iPadCall.dc.html) over the same model instead; the size class is the only input, and a flip never
/// touches the call session.
///
/// Registered as the sensitive `.call` screen, so it is hosted in a SecureContainer while Block screenshots is on.
/// Always drawn in the dark appearance (MSGR-25.4-IOS), like the story viewer.
public struct CallScreenView: View {
    @Bindable private var model: CallModel
    private let onMinimize: () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
        /// MSGR-32.9-IOS: the one input that picks the layout.
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// `onMinimize` is the header's Minimize call (MSGR-8.6-IOS). It is required, so no host can draw the control
    /// without wiring it to the presenter that keeps the call up behind the banner.
    public init(model: CallModel, onMinimize: @escaping () -> Void) {
        self.model = model
        self.onMinimize = onMinimize
    }

    public var body: some View {
        layout
            .background(CallStyle.screenBackground.ignoresSafeArea())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("call-screen")
            // MSGR-25.4-IOS: the call screen is a dark stage (Call.dc.html) in both appearances, so its palette tokens
            // resolve their dark variants over `callBackground` even while the app follows a light device.
            .environment(\.colorScheme, .dark)
            .msgrSensitiveScreen(.call)
            // The environment above darkens only SwiftUI's content; the presentation behind the secure container
            // (what a screenshot shows in its place) and the status bar take the presentation's trait collection,
            // set dark here in either system appearance, as the story viewer does.
            .preferredColorScheme(.dark)
    }

    /// MSGR-32.9-IOS: the layout follows the horizontal size class ONLY (never the device idiom): regular draws
    /// `CallRegularScreen`, compact (and macOS) the screen below. Both read the same `CallModel`, so a flip re-renders
    /// over the same call and neither layout touches the session.
    @ViewBuilder
    private var layout: some View {
        // Each layout is its own identity, swapped at once: a flip arrives inside UIKit's trait-change animation, and a
        // cross-fade would keep the old layout alive (and drawn) under the new one while it ran.
        if usesRegularLayout {
            CallRegularScreen(model: model, onBackToChat: onMinimize)
                .id(CallScreenLayout.regular)
                .transition(.identity)
        } else {
            compactScreen
                .id(CallScreenLayout.compact)
                .transition(.identity)
        }
    }

    private var usesRegularLayout: Bool {
        #if os(iOS)
            horizontalSizeClass == .regular
        #else
            false
        #endif
    }

    private var compactScreen: some View {
        VStack(spacing: CallStyle.screenGap) {
            header
            tiles
            controlBar
        }
        .padding(.horizontal, CallStyle.screenInset)
        .padding(.bottom, CallStyle.screenBottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .callScreenLayoutProbe(.compact, model: model)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: CallStyle.headerGap) {
            minimizeButton
            headerText
        }
        .frame(maxWidth: .infinity, minHeight: CallStyle.headerHeight, alignment: .leading)
    }

    /// MSGR-8.6-IOS: the artboard's 44 pt chevron-down "Minimize call" at the header's leading edge. It only hides this
    /// screen — the call, its peer connection and tracks stay up — and the shell shows the green banner to return.
    private var minimizeButton: some View {
        Button(action: onMinimize) {
            Image(systemName: "chevron.down")
                .resizable()
                .scaledToFit()
                .frame(width: CallStyle.minimizeIconSize, height: CallStyle.minimizeIconSize)
                .foregroundStyle(CallStyle.minimizeForeground)
                .frame(width: CallStyle.minimizeSize, height: CallStyle.minimizeSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .disabled(model.phase == .ended)
        .accessibilityLabel(CallPresenter.minimizeLabel)
        .accessibilityIdentifier("call-minimize")
        .callScreenProbe(id: "call-minimize", label: CallPresenter.minimizeLabel)
    }

    private var headerText: some View {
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, CallStyle.headerGap)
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
        .callScreenProbe(id: "call-peer-tile", label: model.peerName)
    }

    private var selfTile: some View {
        CallTile(
            fill: CallStyle.selfTileFill,
            initials: CallPresenter.you,
            foreground: CallStyle.selfTileForeground,
            caption: model.selfCaption
        )
        .accessibilityIdentifier("call-self-tile")
        .callScreenProbe(id: "call-self-tile", label: model.selfCaption)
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
            .callScreenProbe(
                id: "call-mute",
                label: model.isMuted ? CallPresenter.unmuteLabel : CallPresenter.muteLabel,
                selected: model.isMuted
            )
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
                    .msgrPressFill(
                        CallStyle.endFill,
                        in: RoundedRectangle(cornerRadius: CallStyle.controlCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .disabled(model.phase == .ended)
            .accessibilityIdentifier("call-end")
            .callScreenProbe(
                id: "call-end",
                label: model.canAccept ? CallPresenter.declineLabel : CallPresenter.endLabel
            )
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
                .msgrPressFill(
                    isActive ? AnyShapeStyle(CallStyle.activeControlFill) : AnyShapeStyle(CallStyle.controlFill),
                    in: RoundedRectangle(cornerRadius: CallStyle.controlCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
