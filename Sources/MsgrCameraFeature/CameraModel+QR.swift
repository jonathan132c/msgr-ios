import Foundation

/// QR code detection in the camera (MSGR-31.12-IOS). While a granted camera is open, every code the session decodes
/// (`CameraCapturing.qrCodes()`) is named by the shell's classifier and shown as ONE chip above the zoom pills; there
/// is no separate QR mode, and the shutter never looks at the chip.
///
/// Invariants:
/// - Detection starts only after a granted open configured the session, and stops on close: the reading task is
///   cancelled, the chip cleared, and a code (or a classification) arriving after the close sets nothing (the
///   `session` token).
/// - Flip and an opened review clear the chip (`qrEpoch`), so a classification that finishes afterwards sets nothing.
/// - The same code decoded frame after frame is classified once (it is the chip already, or being classified).
/// - Nothing here opens, follows, fetches or logs a code: the chip's tap goes to the shell, whose classifier decides
///   what a code is.
extension CameraModel {
    /// Starts reading the session's decoded codes for the open that took `token`. The stream is taken at once, so no
    /// code the device decodes from now on is missed.
    func startQRDetection(_ token: Int) {
        qrTask?.cancel()
        let codes = capture.qrCodes()
        qrTask = Task { [weak self] in
            for await text in codes {
                guard !Task.isCancelled, let self else { return }
                await qrDetected(text, token: token)
            }
        }
    }

    /// Stops reading codes and clears the chip (close).
    func stopQRDetection() {
        qrTask?.cancel()
        qrTask = nil
        clearQRChip()
    }

    /// Takes the chip down and drops any classification in flight.
    func clearQRChip() {
        qrChip = nil
        qrPending = nil
        qrEpoch += 1
    }

    /// One decoded code for the open that took `token`: classified, then shown as the chip — unless the camera
    /// closed, reopened, flipped or opened review meanwhile.
    func qrDetected(_ text: String, token: Int) async {
        guard isQRLive(token), text != qrChip?.code, text != qrPending else { return }
        qrPending = text
        let epoch = qrEpoch
        let chip = if let qrClassifier {
            await qrClassifier.chip(for: text)
        } else {
            CameraQRChip.text(text)
        }
        guard epoch == qrEpoch, qrPending == text, isQRLive(token) else { return }
        qrPending = nil
        qrChip = chip
    }

    /// Whether a code for the open that took `token` may still show: that open is on screen, access is granted and no
    /// review is up.
    private func isQRLive(_ token: Int) -> Bool {
        isOpen && session == token && permission == .authorized && review == nil
    }
}
