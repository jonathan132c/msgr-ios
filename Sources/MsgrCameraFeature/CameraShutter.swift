import MsgrDesign
import SwiftUI

/// The shutter (design/msgr/Camera.dc.html; MSGR-31.2-IOS's photo, MSGR-31.4-IOS's video): the 84 pt ring around the
/// fill — white in Photo mode, the warn fade in Video mode — which shrinks from the 66 pt circle to a 30 pt square with
/// 8 pt corners while a clip records (`CameraStyle.shutterInner`), animated except under Reduce Motion, where the state
/// still changes at once.
///
/// A tap is `CameraModel.shutterTapped` (a photo, or Video mode's start / stop). In Photo mode a press held for
/// `CameraStyle.holdToRecordDelay` records instead (`holdBegan`) until it is released (`holdEnded`), and dragging up
/// while holding zooms in (`CameraStyle.holdZoomScale`); the release of a hold never also takes a photo. VoiceOver
/// reads it as one button: Take photo, or Start / Stop recording.
struct CameraShutter: View {
    let model: CameraModel
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The press under the button (the press's first change arms the hold).
    @State private var shutterPress = ShutterPress()
    /// True while the press gesture is active; it resets when the gesture ends AND when the system cancels it.
    @GestureState private var touching = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        let inner = CameraStyle.shutterInner(recording: model.isRecording)
        let animation = CameraStyle.shutterAnimation(reduceMotion: reduceMotion)
        Button(action: tapped) {
            ZStack {
                Circle().strokeBorder(CameraStyle.ink, lineWidth: CameraStyle.shutterRingWidth)
                RoundedRectangle(cornerRadius: inner.cornerRadius)
                    .fill(CameraStyle.shutterFill(mode: model.mode))
                    .frame(width: inner.size, height: inner.size)
                    .scaleEffect(model.isCapturing ? CameraStyle.shutterCapturingScale : 1)
                    .animation(animation, value: model.isCapturing)
                    .animation(animation, value: model.isRecording)
            }
            .frame(width: CameraStyle.shutterSize, height: CameraStyle.shutterSize)
            .contentShape(Circle())
        }
        // The ring has no fill to grow: the press reads as the fill's shape change.
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .simultaneousGesture(pressGesture)
        // A cancelled gesture never calls `onEnded`, but its gesture state still resets: the press ends either way.
        .onChange(of: touching) { _, active in
            if !active {
                pressEnded()
            }
        }
        .onDisappear(perform: pressEnded)
        .disabled(model.isCapturing || !enabled)
        .opacity(enabled ? 1 : CameraStyle.disabledOpacity)
        .accessibilityLabel(CameraPresenter.shutterLabel(mode: model.mode, recording: model.isRecording))
        .accessibilityIdentifier("camera-shutter")
    }

    private func tapped() {
        guard shutterPress.releaseIsTap else { return }
        Task { await model.shutterTapped() }
    }

    /// The press under the button: arms the hold on touch-down, zooms while a hold records; its end (lifted or
    /// cancelled) is `pressEnded`.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in
                state = true
            }
            .onChanged { value in
                if shutterPress.changed() {
                    armHold()
                }
                if shutterPress.holdRecords {
                    model.pinchChanged(scale: CameraStyle.holdZoomScale(dragUp: -value.translation.height))
                }
            }
            .onEnded { _ in
                pressEnded()
            }
    }

    /// The press ended — released, cancelled by the system (the first clip's microphone prompt) or the view gone:
    /// disarms the hold and ends a recording one. Only the first call for a press does anything.
    private func pressEnded() {
        holdTask?.cancel()
        holdTask = nil
        guard shutterPress.ended() else { return }
        model.pinchEnded()
        Task { await model.holdEnded() }
    }

    /// Photo mode only: still pressed after the hold delay, the press records.
    private func armHold() {
        holdTask?.cancel()
        guard enabled, model.mode == .photo, !model.isRecording, model.review == nil else { return }
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: CameraStyle.holdToRecordDelay)
            guard !Task.isCancelled, shutterPress.holdFired() else { return }
            await model.holdBegan()
        }
    }
}
