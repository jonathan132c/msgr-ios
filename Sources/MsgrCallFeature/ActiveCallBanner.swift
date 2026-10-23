import MsgrDesign
import SwiftUI

/// The green active-call banner (MSGR-8.6-IOS): what a minimized call leaves at the top of the app, above every tab and
/// the open conversation, until it ends. It draws the SAME `CallModel` the call screen drew — the peer's trusted name
/// (the conversation title, never an aci) and its state or running duration — and a tap hands back to `onReturn`,
/// which re-presents that model; nothing here places, accepts or rebuilds a call. Every value comes from `CallStyle`;
/// the bar is at least 44 pt tall. It is a bar, not a screen: it is NOT registered with `msgrSensitiveScreen` (whose
/// SecureContainer is a full-screen, safe-area-ignoring host with a recording shield and would take half the window in
/// a stack); the screens around it keep their own registrations.
public struct ActiveCallBanner: View {
    private let model: CallModel
    private let onReturn: () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: CallModel, onReturn: @escaping () -> Void) {
        self.model = model
        self.onReturn = onReturn
    }

    public var body: some View {
        Button(action: onReturn) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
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
                    Text(model.stateText(at: context.date))
                        .font(CallStyle.bannerStateFont)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(CallStyle.bannerForeground)
                .padding(.horizontal, CallStyle.bannerInset)
                .frame(maxWidth: .infinity, minHeight: CallStyle.bannerHeight)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .background(CallStyle.bannerFill.ignoresSafeArea(edges: .top))
        .accessibilityLabel(model.peerName)
        .accessibilityValue(model.stateText)
        .accessibilityHint(CallPresenter.returnToCallHint)
        .accessibilityIdentifier("active-call-banner")
    }
}
