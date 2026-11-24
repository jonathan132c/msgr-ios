import MsgrDesign
import SwiftUI

/// The green active-call banner (MSGR-8.6-IOS): what a minimized call leaves at the top of the app, above every tab and
/// the open conversation, until it ends. It draws the SAME `CallModel` the call screen drew — the peer's trusted name
/// (the conversation title, never an aci) and its state or running duration — and a tap hands back to `onReturn`,
/// which re-presents that model; nothing here places, accepts or rebuilds a call. Every value comes from `CallStyle`;
/// the bar is at least 44 pt tall. It sits above the tabs, outside every sensitive screen's container, yet shows who
/// the user is talking to and for how long — so it carries its own protection: `msgrSensitiveBar()` hosts it in a
/// SecureContainer while Block screenshots is on (a screenshot or recording shows black where the name and state are),
/// sized to the bar rather than the window. It is a bar, not a screen, so it never registers a `SensitiveScreen`; the
/// screens around it keep their own registrations.
public struct ActiveCallBanner: View {
    private let model: CallModel
    private let onReturn: @MainActor () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: CallModel, onReturn: @escaping @MainActor () -> Void) {
        self.model = model
        self.onReturn = onReturn
    }

    public var body: some View {
        // The timeline drives the visible state AND the VoiceOver value from the same tick, so VoiceOver reads the
        // running duration the bar shows rather than the one from the last phase change.
        // `@Sendable` over values read here: the secure bar host may render this timeline off the main thread, where a
        // main-actor-isolated closure (any non-Sendable closure written in this body) traps the isolation check.
        let phase = model.phase, connectedAt = model.connectedAt, isVideo = model.isVideo
        let peerName = model.peerName, onReturn = onReturn
        TimelineView(.periodic(from: .now, by: 1)) { @Sendable context in
            let stateText = CallModel.stateText(
                phase: phase,
                connectedAt: connectedAt,
                isVideo: isVideo,
                at: context.date
            )
            Button(action: onReturn) {
                HStack(spacing: CallStyle.bannerGap) {
                    Image(systemName: isVideo ? "video.fill" : "phone.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: CallStyle.bannerIconSize, height: CallStyle.bannerIconSize)
                        .accessibilityHidden(true)
                    Text(peerName)
                        .font(CallStyle.bannerNameFont)
                        .lineLimit(1)
                    Spacer(minLength: CallStyle.bannerGap)
                    Text(stateText)
                        .font(CallStyle.bannerStateFont)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(CallStyle.bannerForeground)
                .padding(.horizontal, CallStyle.bannerInset)
                .frame(maxWidth: .infinity, minHeight: CallStyle.bannerHeight)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(CallPresenter.bannerLabel(peerName: peerName))
            .accessibilityValue(stateText)
            .accessibilityHint(CallPresenter.returnToCallHint)
            .accessibilityIdentifier("active-call-banner")
        }
        // Outside the `@Sendable` content: `.plain` is main-actor-isolated, and a button style reaches the button
        // inside through the environment.
        .buttonStyle(.plain)
        // The fill stays inside the bar: it never runs under the status bar, whose glyphs stay light in the shell's
        // forced dark scheme and would be unreadable on the lime accent.
        .background(CallStyle.bannerFill)
        .msgrSensitiveBar()
    }
}
