import MsgrDesign
import SwiftUI

/// Send (`camera-send-button`, design/msgr/CameraSend.dc.html: 50 pt, radius 17, the accent fade under on-accent ink,
/// raised / muted while disabled): the Send to sheet's last element, or — for a review opened from a conversation,
/// which has no sheet (MSGR-31.10-IOS) — the bottom of the review, reading "Send".
struct CameraSendButton: View {
    let model: CameraSendModel
    var photoReady = true

    var body: some View {
        let enabled = model.canSend && photoReady
        return Button { model.send() } label: {
            HStack(spacing: CameraSendStyle.buttonGap) {
                Text(model.sendLabel).font(CameraSendStyle.buttonFont)
                Image(systemName: "arrow.right")
                    .font(.system(size: CameraSendStyle.buttonIconSize, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(CameraSendStyle.sendInk(enabled: enabled))
            .frame(maxWidth: .infinity, minHeight: CameraSendStyle.buttonHeight)
            .msgrPressFill(
                CameraSendStyle.sendFill(enabled: enabled),
                in: RoundedRectangle(cornerRadius: CameraSendStyle.buttonCornerRadius)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!enabled)
        .accessibilityLabel(model.sendLabel)
        .accessibilityIdentifier("camera-send-button")
    }
}
