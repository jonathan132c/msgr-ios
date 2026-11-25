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
    private let onReturn: () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The 1 Hz tick that re-runs the body, so the running duration advances.
    @State private var second: UInt64 = 0

    public init(model: CallModel, onReturn: @escaping () -> Void) {
        self.model = model
        self.onReturn = onReturn
    }

    public var body: some View {
        // One tick drives the visible state AND the VoiceOver value, so VoiceOver reads the running duration the bar
        // shows rather than the one from the last phase change. Never a `TimelineView`: this bar sits in the secure bar
        // host, where SwiftUI evaluates a timeline's content off the main thread (a main-actor closure traps there and
        // a `@Sendable` one is never composited); a state tick keeps every read and redraw on the main actor.
        let stateText = stateText(tick: second)
        Group {
            Button(action: onReturn) {
                HStack(spacing: CallStyle.bannerGap) {
                    Image(systemName: model.isVideo ? "video.fill" : "phone.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: CallStyle.bannerIconSize, height: CallStyle.bannerIconSize)
                        .accessibilityHidden(true)
                    Text(model.peerName)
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
            .buttonStyle(.plain)
            .accessibilityLabel(CallPresenter.bannerLabel(peerName: model.peerName))
            .accessibilityValue(stateText)
            .accessibilityHint(CallPresenter.returnToCallHint)
            .accessibilityIdentifier("active-call-banner")
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                second &+= 1
            }
        }
        // The fill stays inside the bar: it never runs under the status bar, whose glyphs stay light in the shell's
        // forced dark scheme and would be unreadable on the lime accent.
        .background(CallStyle.bannerFill)
        .msgrSensitiveBar()
    }

    /// The state line now; `tick` is read only so each tick re-runs the body.
    private func stateText(tick _: UInt64) -> String {
        model.stateText
    }
}
