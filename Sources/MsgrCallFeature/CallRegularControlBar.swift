import MsgrDesign
import SwiftUI

/// The regular-width call's floating "Call controls" bar (MSGR-32.9-IOS, design/msgr/iPadCall.dc.html): Mute, Camera
/// (video calls) and More at 56 pt, a divider, then Leave call at 88 x 56 pt. A toggled control (muted, camera off) is
/// filled with the shared accent fade. While an incoming call rings, Accept takes the Camera and More slots and Leave
/// call reads "Decline". The artboard's Share screen and Raise hand are group-call chrome and are not drawn.
struct CallRegularControlBar: View {
    @Bindable var model: CallModel

    var body: some View {
        HStack(spacing: CallStyle.Regular.barGap) {
            muteButton
            if model.canAccept {
                acceptButton
            } else {
                if model.isVideo {
                    cameraButton
                }
                moreMenu
            }
            divider
            leaveButton
        }
        .padding(CallStyle.Regular.barPadding)
        .background(
            CallStyle.Regular.barFill,
            in: RoundedRectangle(cornerRadius: CallStyle.Regular.barCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: CallStyle.Regular.barCornerRadius, style: .continuous)
                .strokeBorder(CallStyle.Regular.barBorder, lineWidth: CallStyle.Regular.barBorderWidth)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(CallPresenter.callControlsLabel)
        .accessibilityIdentifier("call-controls")
        .callScreenProbe(id: "call-controls", label: CallPresenter.callControlsLabel)
        .frame(maxWidth: .infinity)
    }

    // MARK: Controls

    private var muteButton: some View {
        let label = model.isMuted ? CallPresenter.regularUnmuteLabel : CallPresenter.regularMuteLabel
        return controlButton(
            systemName: model.isMuted ? "mic.slash" : "mic",
            toggled: model.isMuted
        ) {
            Task { await model.toggleMute() }
        }
        .disabled(model.canAccept || model.phase == .ended)
        .accessibilityLabel(label)
        .accessibilityValue(model.isMuted ? CallPresenter.microphoneOff : CallPresenter.microphoneOn)
        .accessibilityAddTraits(model.isMuted ? .isSelected : [])
        .accessibilityIdentifier("call-mute")
        .callScreenProbe(id: "call-mute", label: label, selected: model.isMuted)
    }

    /// The artboard draws the camera as toggled while it is OFF (`camOff` → the accent fill).
    private var cameraButton: some View {
        let label = CallPresenter.cameraLabel(model.camera)
        let toggled = !model.camera.isActive
        return controlButton(
            systemName: model.camera.isActive ? "video" : "video.slash",
            toggled: toggled
        ) {
            Task { await model.toggleCamera() }
        }
        .disabled(!model.canControlCamera)
        .accessibilityLabel(label)
        .accessibilityValue(CallPresenter.cameraValue(model.camera))
        .accessibilityAddTraits(toggled ? .isSelected : [])
        .accessibilityIdentifier("call-camera")
        .callScreenProbe(id: "call-camera", label: label, selected: toggled)
    }

    /// More call options: Flip camera on a video call. A voice call has nothing to list, so it is disabled.
    private var moreMenu: some View {
        MsgrPressMenu(paintsLabel: false) {
            if model.isVideo {
                Button(CallPresenter.flipLabel) {
                    Task { await model.flipCamera() }
                }
                .disabled(!model.canControlCamera)
                .accessibilityValue(CallPresenter.facingValue(model.facing))
                .accessibilityIdentifier("call-flip")
            }
        } label: {
            controlLabel(systemName: "ellipsis", toggled: false)
        }
        .disabled(!model.isVideo)
        .accessibilityLabel(CallPresenter.moreOptionsLabel)
        .accessibilityIdentifier("call-more")
        .callScreenProbe(id: "call-more", label: CallPresenter.moreOptionsLabel)
    }

    private var acceptButton: some View {
        controlButton(systemName: "phone", toggled: true) {
            Task { await model.accept() }
        }
        .accessibilityLabel(CallPresenter.acceptLabel)
        .accessibilityIdentifier("call-accept")
        .callScreenProbe(id: "call-accept", label: CallPresenter.acceptLabel)
    }

    private var divider: some View {
        Rectangle()
            .fill(CallStyle.Regular.dividerColor)
            .frame(width: CallStyle.Regular.dividerWidth, height: CallStyle.Regular.dividerHeight)
            .padding(.horizontal, CallStyle.Regular.dividerMargin)
            .accessibilityHidden(true)
    }

    private var leaveButton: some View {
        let label = model.canAccept ? CallPresenter.declineLabel : CallPresenter.leaveCallLabel
        return Button {
            Task { await model.end() }
        } label: {
            Image(systemName: "phone.down")
                .resizable()
                .scaledToFit()
                .frame(width: CallStyle.Regular.leaveIconSize, height: CallStyle.Regular.leaveIconSize)
                .foregroundStyle(CallStyle.Regular.leaveForeground)
                .frame(width: CallStyle.Regular.leaveWidth, height: CallStyle.Regular.leaveHeight)
                .msgrPressFill(
                    CallStyle.Regular.leaveFill,
                    in: RoundedRectangle(cornerRadius: CallStyle.Regular.controlCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(model.phase == .ended)
        .accessibilityLabel(label)
        .accessibilityIdentifier("call-leave")
        .callScreenProbe(id: "call-leave", label: label)
    }

    // MARK: Pieces

    private func controlLabel(systemName: String, toggled: Bool) -> some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .frame(width: CallStyle.Regular.controlIconSize, height: CallStyle.Regular.controlIconSize)
            .foregroundStyle(CallStyle.Regular.controlForeground(toggled: toggled))
            .frame(width: CallStyle.Regular.controlSize, height: CallStyle.Regular.controlSize)
            .msgrPressFill(
                CallStyle.Regular.controlFill(toggled: toggled),
                in: RoundedRectangle(cornerRadius: CallStyle.Regular.controlCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
    }

    private func controlButton(systemName: String, toggled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            controlLabel(systemName: systemName, toggled: toggled)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
    }
}
