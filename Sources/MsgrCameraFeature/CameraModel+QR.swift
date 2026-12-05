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
/// - MSGR-11.218-IOS: the chip goes once its code leaves the view. The reader yields only when a frame decodes a code,
///   so a chip no frame has decoded for `qrChipLinger` is taken down (on the injected `sleep` clock); each decode of
///   the chip's own code re-arms that timer without classifying it again. Expiry is not a stop: detection goes on,
///   and the code seen again shows its chip again. Flip, review and close still clear at once and cancel the timer,
///   and a timer of an earlier chip, open or camera clears nothing. While the shell is still answering the chip's tap
///   (`holdQRChip`) no linger runs, so the chip's spinner stays until the answer is in.
/// - Nothing here opens, follows, fetches or logs a code: the chip's tap goes to the shell, whose classifier decides
///   what a code is.
extension CameraModel {
    /// How long the chip stays after the last frame that decoded its code (MSGR-11.218-IOS). No design source draws the
    /// chip, so this is the ticket's value: long enough to reach for the chip after a small move of the phone, short
    /// enough that a tap never acts on a code long out of view.
    static let qrChipLinger: Duration = .seconds(2)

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

    /// Takes the chip down, drops any classification in flight and stops the chip's linger.
    func clearQRChip() {
        qrExpiryTask?.cancel()
        qrExpiryTask = nil
        qrChip = nil
        qrPending = nil
        qrEpoch += 1
    }

    /// One decoded code for the open that took `token`: classified, then shown as the chip — unless the camera
    /// closed, reopened, flipped or opened review meanwhile. The chip's own code only keeps it up another linger.
    func qrDetected(_ text: String, token: Int) async {
        guard isQRLive(token) else { return }
        if text == qrChip?.code {
            armQRExpiry(token)
            return
        }
        guard text != qrPending else { return }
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
        armQRExpiry(token)
    }

    /// (Re)starts the chip's linger for the open that took `token`: when it elapses the chip is taken down, unless the
    /// chip was cleared (or the camera closed, reopened, flipped or opened review) meanwhile. A classification still
    /// running for another code is left alone.
    private func armQRExpiry(_ token: Int) {
        qrExpiryTask?.cancel()
        qrExpiryTask = nil
        guard !qrChipHeld else { return }
        let epoch = qrEpoch
        qrExpiryTask = Task { [weak self, sleep] in
            await sleep(Self.qrChipLinger)
            guard !Task.isCancelled, let self, epoch == qrEpoch, isQRLive(token) else { return }
            qrChip = nil
            qrExpiryTask = nil
        }
    }

    /// MSGR-11.218-IOS: while the shell is still answering the chip's tap (`held`), the linger does not take the chip
    /// and its spinner down; once released, a fresh linger starts for a chip still up.
    public func holdQRChip(_ held: Bool) {
        guard held != qrChipHeld else { return }
        qrChipHeld = held
        if held {
            qrExpiryTask?.cancel()
            qrExpiryTask = nil
        } else if qrChip != nil, isQRLive(session) {
            armQRExpiry(session)
        }
    }

    /// Whether a code for the open that took `token` may still show: that open is on screen, access is granted and no
    /// review is up.
    private func isQRLive(_ token: Int) -> Bool {
        isOpen && session == token && permission == .authorized && review == nil
    }
}
