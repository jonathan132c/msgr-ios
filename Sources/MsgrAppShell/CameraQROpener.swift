import MsgrCameraFeature
import MsgrCore
import Observation

/// The camera sheet's answer to a chip's tap (MSGR-11.218-IOS, a MSGR-31.12-IOS review nit): the screen it opened
/// over the camera, and whether a tap (or a username's Add) is still being answered. While `isOpening` the chip is
/// drawn disabled with a spinner (`CameraScreenView(qrOpening:)`) and the "Add …?" sheet's Add likewise, so a tap that
/// waits on a lookup or a safety number comparison shows it is working; a second tap meanwhile starts nothing.
@MainActor
@Observable
final class CameraQROpener {
    /// The screen up over the camera, or nil.
    var destination: CameraQRDestination?
    /// From a tap (or Add) until its lookup answered.
    private(set) var isOpening = false
    /// The answer in flight; tests await it.
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    /// A chip's tap: ignored while a screen is up or another tap is being answered.
    func open(_ chip: CameraQRChip, with actions: CameraQRActions?) {
        guard let actions, destination == nil, !isOpening else { return }
        answer { await actions.destination(for: chip) }
    }

    /// Add on a username link's "Add …?": only now is the username looked up (and its conversation opened).
    func confirmContact(_ username: Username, with actions: CameraQRActions?) {
        guard let actions, !isOpening else { return }
        answer { await actions.confirmContact(username) }
    }

    private func answer(_ lookup: @escaping @MainActor () async -> CameraQRDestination?) {
        isOpening = true
        task = Task {
            let answered = await lookup()
            destination = answered
            isOpening = false
        }
    }
}
