import CoreGraphics
import Foundation

/// Where Blur faces' one detection per capture stands (MSGR-31.8-IOS).
public enum CameraFaceDetectionState: Equatable, Sendable {
    /// Not started: the tool has not been turned on for this capture.
    case idle
    /// The on-device detector is running.
    case detecting
    /// It finished and added `count` areas (0 is a photo with no face, not a failure).
    case finished(count: Int)
    /// The detector threw: nothing was added, and it is not run again for this capture.
    case failed
}

/// MSGR-31.8-IOS: Blur faces over the review's ONE `CameraEditList`. Turning the tool on detects the faces ON THE
/// DEVICE (the seam's `detectFaces`, Vision) once per capture and adds one `detected` area per face; a drag adds a
/// `drawn` one and a tap removes one. The areas are entries of the list (memory only), blurred into the photo only
/// inside Send, before the shell's pipeline strips the metadata and seals it; Back discards them with the capture. Blur
/// faces is for photos only — a clip (whose toolbar offers only Add text) refuses every call here.
public extension CameraSendModel {
    /// Detects the faces of the photo once. A no-op for a clip, while a detection is running or after one finished or
    /// failed. The result is added on the main actor, turned by the CURRENT quarter turns, so a rotate during detection
    /// is honoured; a throw sets `.failed` and adds nothing.
    func startFaceDetection() {
        guard isAvailable(.blurFaces), faceDetection == .idle, let capture else { return }
        faceDetection = .detecting
        let detect = seams.detectFaces
        let data = capture.data
        detectionTask = Task {
            do {
                let faces = try await detect(data)
                finishFaceDetection(faces)
            } catch {
                faceDetection = .failed
            }
        }
    }

    /// A drag from `start` to `end` ended on the preview drawn in `fitted`: adds the area it spans. Only while Blur
    /// faces is active, never for a clip; a drag smaller than the minimum adds nothing.
    func addBlurArea(from start: CGPoint, to end: CGPoint, fitted: CGRect, pixelSize: CGSize) {
        guard isAvailable(.blurFaces), isActive(.blurFaces),
              let area = editList.blurArea(from: start, to: end, fitted: fitted, pixelSize: pixelSize)
        else { return }
        editList.addBlurArea(area)
    }

    /// VoiceOver's "Add blur area" (it cannot drag): a drawn area centred on the visible picture.
    func addCentredBlurArea(pixelSize: CGSize) {
        guard isAvailable(.blurFaces), isActive(.blurFaces),
              let area = editList.centredBlurArea(pixelSize: pixelSize)
        else { return }
        editList.addBlurArea(area)
    }

    /// A tap at `point` on the preview drawn in `fitted`: removes the topmost area under it; nothing when none is.
    func removeBlurArea(at point: CGPoint, fitted: CGRect, pixelSize: CGSize) {
        guard isAvailable(.blurFaces),
              let index = editList.blurAreaIndex(at: point, fitted: fitted, pixelSize: pixelSize)
        else { return }
        editList.removeBlurArea(at: index)
    }

    /// A tap on the area at `index` (its own outline, or VoiceOver's default action): removes it.
    func removeBlurArea(index: Int) {
        guard isAvailable(.blurFaces) else { return }
        editList.removeBlurArea(at: index)
    }

    private func finishFaceDetection(_ faces: [CGRect]) {
        faceDetection = .finished(count: editList.addDetectedFaces(faces))
    }
}
