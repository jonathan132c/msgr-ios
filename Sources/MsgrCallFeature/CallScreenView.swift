import MsgrCore
import MsgrDesign
import SwiftUI

/// The foreground 1:1 voice call screen (MSGR-8.3-IOS), drawn from design/msgr/Call.dc.html's audio state: the header
/// with the peer name and the accent lock + "Encrypted · relayed" / "Encrypted · direct" line (plus the call state or
/// running duration), the peer's initials tile and this device's "You" tile captioned "Camera off", and the pill
/// control bar with Mute and the coral End (Accept while an incoming call rings). The artboard's group-only chrome —
/// Copy call link, Share screen, Raise hand, "+7 View everyone" — and its camera / minimize controls are not drawn:
/// video is MSGR-8.4-IOS, minimize MSGR-8.6-IOS. Every value comes from `CallStyle`; every control is at least 44 pt.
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

    private var tiles: some View {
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

    private var peerTile: some View {
        let tint = CallStyle.peerTint(index: model.tintIndex)
        return tile(
            fill: tint.background,
            initials: model.initials,
            foreground: tint.foreground,
            caption: model.peerName
        )
        .accessibilityIdentifier("call-peer-tile")
    }

    private var selfTile: some View {
        tile(
            fill: CallStyle.selfTileFill,
            initials: CallPresenter.you,
            foreground: CallStyle.selfTileForeground,
            caption: model.selfCaption
        )
        .accessibilityIdentifier("call-self-tile")
    }

    private func tile(fill: Color, initials: String, foreground: Color, caption: String) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: CallStyle.tileCornerRadius, style: .continuous)
                .fill(fill)
            Text(initials)
                .font(CallStyle.initialsFont)
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
            Text(caption)
                .font(CallStyle.captionFont)
                .foregroundStyle(CallStyle.captionForeground)
                .lineLimit(1)
                .padding(.horizontal, CallStyle.captionPadding)
                .frame(height: CallStyle.captionHeight)
                .background(
                    CallStyle.captionFill,
                    in: RoundedRectangle(cornerRadius: CallStyle.captionCornerRadius, style: .continuous)
                )
                .padding(CallStyle.captionInset)
        }
        .accessibilityElement(children: .combine)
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
