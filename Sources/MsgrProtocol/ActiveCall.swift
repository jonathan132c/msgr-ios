import Foundation
import MsgrCore

/// The active call's state, owned by `CallCoordinator`.
struct ActiveCall {
    var session: CallSession
    var phase: CallPhase
    var peer: (any PeerConnecting)?
    var peerEvents: AsyncStream<PeerConnectionEvent>.Continuation?
    var eventTask: Task<Void, Never>?
    /// An incoming call's offer SDP, held until Accept.
    var remoteOffer: String?
    var remoteDescriptionSet = false
    var pendingRemote: [CallContent.Candidate] = []
    var localDescriptionSent = false
    var pendingLocal: [CallContent.Candidate] = []
    var muted = false
    var transport: CallTransportState = .unknown
    /// MSGR-8.4-IOS — camera access as last answered (`nil` until asked; a voice call never asks).
    var cameraAccess: Bool?
    /// Whether the user wants the camera on (a video call starts with it on).
    var cameraWanted = true
    var facing: CameraFacing = .front
    /// What the peer connection was last told; `nil` until told.
    var appliedVideo: Bool?
    var appliedFacing: CameraFacing?
    /// Whether a video reconcile loop is running (it re-reads the intent after every suspension).
    var videoReconciling = false
    var publishedCamera: CallCameraState = .off
    var publishedFacing: CameraFacing = .front

    /// The camera as the screen may show it: `.on` ONLY when access was granted, the user wants it on AND the peer's
    /// video track was enabled.
    var cameraState: CallCameraState {
        guard session.video else { return .off }
        if cameraAccess == false {
            return .denied
        }
        return cameraWanted && cameraAccess == true && appliedVideo == true ? .on : .off
    }

    /// Whether the outgoing video track should be enabled now.
    var videoIntent: Bool {
        session.video && cameraWanted && cameraAccess == true
    }

    init(session: CallSession, phase: CallPhase, remoteOffer: String? = nil) {
        self.session = session
        self.phase = phase
        self.remoteOffer = remoteOffer
    }
}
