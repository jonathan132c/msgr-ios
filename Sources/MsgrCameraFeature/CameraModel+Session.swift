import Foundation

// MARK: Session

/// The review hand-off, the zoom chain and the session configure, split out of CameraModel.swift (MSGR-31.4-IOS) so
/// the model stays within the lint's file and type-body limits; behaviour unchanged.
extension CameraModel {
    /// Writes `bytes` to the protected store OFF the main actor (multi-MB file I/O never blocks the shutter → review
    /// path), then opens review — unless the sheet closed meanwhile, which deletes the file instead.
    func toReview(_ bytes: Data, pickedPhoto: Bool = false) async throws {
        if !pickedPhoto {
            isWriting = true
        }
        defer {
            if !pickedPhoto {
                isWriting = false
            }
        }
        let token = session
        let store = store
        let kind = pickedPhoto ? CameraCaptureKind.photo : captureKind
        let written = try await Task.detached { try store.write(bytes, kind: kind) }.value
        guard isCurrent(token), !Task.isCancelled else {
            await Task.detached { store.discard(written) }.value
            return
        }
        review = written
        clearQRChip()
    }

    /// Queues the current `zoomFactor` behind the zoom write in flight and cancels the superseded one: a write that has
    /// not started yet is skipped, and writes reach the device in order, so it settles on the newest factor.
    func applyZoom() {
        let factor = zoomFactor
        let previous = zoomTask
        previous?.cancel()
        let capture = capture
        zoomTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await capture.setZoom(factor)
        }
    }

    /// Configures the session for the open that took `token`; a close (or reopen) during either await configures
    /// nothing, and a close during the configure itself stops the session it started.
    func reconfigure(_ token: Int) async {
        let lenses = await capture.lenses(at: position)
        guard isCurrent(token) else { return }
        pills = CameraLensPills.pills(for: lenses)
        let configuration = CameraConfiguration(position: position, zoomFactor: zoomFactor, mode: mode)
        do {
            try await capture.configure(configuration)
        } catch {
            // No usable camera (the simulator without a fixture): the same in-screen message as a refusal.
            if isCurrent(token) {
                permission = .denied
            }
            return
        }
        if !isOpen {
            await capture.stop()
        }
    }
}
