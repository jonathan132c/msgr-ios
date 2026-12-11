import MsgrDesign
import SwiftUI

/// The call at regular width (MSGR-32.9-IOS, design/msgr/iPadCall.dc.html): the header with Back to chat, the name and
/// "End-to-end encrypted · <duration>", two equal tiles, and the floating "Call controls" bar. It draws the SAME
/// `CallModel` as the compact screen and only reads it: nothing here touches the call session from `body`, `onAppear`
/// or `onDisappear`, so a size-class flip re-renders without a reconnect, renegotiation or camera restart. The
/// artboard's group-only chrome (the six-tile grid, People, Call link, Share screen, Raise hand) waits for group calls.
struct CallRegularScreen: View {
    @Bindable var model: CallModel
    /// Back to chat: the compact Minimize call, which leaves the call up behind the return-to-call bar.
    let onBackToChat: () -> Void

    var body: some View {
        VStack(spacing: CallStyle.Regular.screenGap) {
            header
            CallRegularTiles(model: model)
            CallRegularControlBar(model: model)
        }
        .padding(.top, CallStyle.Regular.screenTop)
        .padding(.horizontal, CallStyle.Regular.screenSide)
        .padding(.bottom, CallStyle.Regular.screenBottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .callScreenLayoutProbe(.regular, model: model)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: CallStyle.Regular.headerGap) {
            backButton
            VStack(alignment: .leading, spacing: CallStyle.Regular.titleGap) {
                Text(model.peerName)
                    .font(CallStyle.Regular.titleFont)
                    .foregroundStyle(CallStyle.Regular.titleForeground)
                    .lineLimit(1)
                    .accessibilityIdentifier("call-peer-name")
                    .callScreenProbe(id: "call-peer-name", label: model.peerName)
                status
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: CallStyle.Regular.headerHeight, alignment: .leading)
    }

    private var backButton: some View {
        Button(action: onBackToChat) {
            Image(systemName: "chevron.left")
                .resizable()
                .scaledToFit()
                .frame(width: CallStyle.Regular.backIconSize, height: CallStyle.Regular.backIconSize)
                .foregroundStyle(CallStyle.Regular.backForeground)
                .frame(width: CallStyle.Regular.backSize, height: CallStyle.Regular.backSize)
                .msgrPressFill(
                    CallStyle.Regular.backFill,
                    in: RoundedRectangle(cornerRadius: CallStyle.Regular.backCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(model.phase == .ended)
        .accessibilityLabel(CallPresenter.backToChatLabel)
        .accessibilityIdentifier("call-back-to-chat")
        .callScreenProbe(id: "call-back-to-chat", label: CallPresenter.backToChatLabel)
    }

    /// The lock and "End-to-end encrypted · <state>" (the running duration in the mono face; every other state in the
    /// body face), one accessibility element whose value stays the candidate pair's "Encrypted · relayed" / "direct"
    /// line.
    private var status: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let state = model.stateText(at: context.date)
            let lead = CallPresenter.encryptedPrefix + CallPresenter.statusSeparator
            let stateLine = Text(state).font(CallStyle.Regular.stateFont(for: model.phase))
            HStack(spacing: CallStyle.Regular.statusGap) {
                Image(systemName: "lock")
                    .resizable()
                    .scaledToFit()
                    .frame(width: CallStyle.Regular.lockSize, height: CallStyle.Regular.lockSize)
                Text("\(lead)\(stateLine)")
                    .font(CallStyle.Regular.statusFont)
                    .lineLimit(1)
            }
            .foregroundStyle(CallStyle.Regular.statusForeground)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(CallPresenter.regularStatus(state: state))
            .accessibilityValue(model.statusText)
            .accessibilityIdentifier("call-status")
            .callScreenProbe(id: "call-status", label: CallPresenter.regularStatus(state: state))
        }
    }
}
