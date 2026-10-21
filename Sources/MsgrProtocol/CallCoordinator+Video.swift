import Foundation
import MsgrCore

/// The video side of `CallCoordinator` (MSGR-8.4-IOS): camera access, the camera on / off intent and Flip camera,
/// registered in the ONE coordinator MSGR-8.3-IOS owns — no parallel state machine, no optional "video disabled"
/// switch. Every intent is the latest one wins: the reconcile loop re-reads it after every suspension, so a toggle
/// made while the peer is still being told something earlier is never lost or applied out of order.
public extension CallCoordinator {
    /// Turns `callId`'s camera on or off. Turning it on asks for camera access again (it may have changed since the
    /// call started); denied access keeps the video track disabled and the camera `.denied`, never `.on`. Turning it
    /// on after a capture that never started (MSGR-11.42-IOS) tries the start again. A no-op for a voice call or any
    /// other id.
    func setCameraEnabled(_ enabled: Bool, callId: String) async {
        guard var call = active, call.session.callId == callId, call.session.video else { return }
        call.cameraWanted = enabled
        if enabled, call.appliedVideo == true, call.captureLive == false {
            call.appliedVideo = nil
        }
        active = call
        if enabled {
            let granted = await camera.requestCameraAccess()
            guard var current = active, current.session.callId == callId else { return }
            current.cameraAccess = granted
            active = current
        }
        await reconcileVideo(callId: callId)
        publishCamera(callId)
    }

    /// Switches `callId`'s capture camera between front and back. A no-op for a voice call or any other id.
    func flipCamera(callId: String) async {
        guard var call = active, call.session.callId == callId, call.session.video else { return }
        call.facing = call.facing.flipped
        active = call
        await reconcileVideo(callId: callId)
        publishCamera(callId)
    }

    /// The camera of the active call, if any (`.off` for a voice call).
    var activeCamera: CallCameraState? {
        active?.cameraState
    }
}

extension CallCoordinator {
    /// Asks for camera access for a video call (start or accept), before its peer connection exists; a no-op for a
    /// voice call. A denial is published at once as `.denied`.
    func authorizeCamera(_ callId: String) async {
        guard let call = active, call.session.callId == callId, call.session.video else { return }
        let granted = await camera.requestCameraAccess()
        guard var current = active, current.session.callId == callId else { return }
        current.cameraAccess = granted
        active = current
        publishCamera(callId)
    }

    /// Brings the peer connection's video track and capture camera to the latest intent. One loop per call at a time:
    /// a second caller returns and the running loop picks its intent up after the current suspension. Never touches
    /// the video seam of a voice call.
    func reconcileVideo(callId: String) async {
        guard var call = active, call.session.callId == callId, call.session.video, call.peer != nil,
              !call.videoReconciling else { return }
        call.videoReconciling = true
        active = call
        while let current = active, current.session.callId == callId, let peer = current.peer {
            let facing = current.facing
            let enabled = current.videoIntent
            if current.appliedFacing != facing {
                await peer.setCameraFacing(facing)
                guard var after = active, after.session.callId == callId else { return }
                after.appliedFacing = facing
                active = after
            } else if current.appliedVideo != enabled {
                let live = await peer.setVideoEnabled(enabled)
                guard var after = active, after.session.callId == callId else { return }
                // `appliedVideo` records what was asked (so the loop converges); `captureLive` what the peer did.
                after.appliedVideo = enabled
                after.captureLive = live
                active = after
            } else {
                break
            }
        }
        guard var done = active, done.session.callId == callId else { return }
        done.videoReconciling = false
        active = done
        publishCamera(callId)
    }

    /// Publishes `callId`'s camera state and capture camera when either changed since it was last published (the
    /// capture camera only once the peer connection applied it). Held while a reconcile loop runs; its owner publishes.
    func publishCamera(_ callId: String) {
        guard var call = active, call.session.callId == callId, call.session.video,
              !call.videoReconciling else { return }
        let state = call.cameraState
        let facing = call.facing
        let newState = state != call.publishedCamera
        let newFacing = call.appliedFacing == facing && facing != call.publishedFacing
        guard newState || newFacing else { return }
        call.publishedCamera = state
        if newFacing {
            call.publishedFacing = facing
        }
        active = call
        if newFacing {
            publish(.facing(callId: callId, facing))
        }
        if newState {
            publish(.camera(callId: callId, state))
        }
    }
}
