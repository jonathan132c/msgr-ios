import Foundation
import SwiftUI
#if os(iOS)
    import AVFoundation
    import UIKit
#endif

/// Where a clip is in its life (MSGR-31.4-IOS): a tap or hold moves idle → starting → recording, a stop recording →
/// stopping → idle (with review open, or the failure line).
enum RecordingPhase: Equatable {
    case idle
    case starting
    case recording
    case stopping
}

/// MSGR-31.4-IOS: video recording. Video mode records from one shutter tap to the next; Photo mode records while the
/// shutter is held (`holdBegan` / `holdEnded`). The microphone is asked only when the first clip starts; refused, the
/// clip records with no audio track and the status line says so. The recording clock is the injected `tick` (one call
/// per second), so the timer, the "10 seconds left" warning at 00:50 and the automatic stop at 01:00 are driven, never
/// raced, in tests. A stop — a tap, a release, the limit, or an interruption (the app resigning active for a call, the
/// background or the lock; the capture session interrupted) — keeps the clip and opens review with it. Switching modes
/// or flipping the camera mid-clip never stops it: a flip is only the session's `configure`, so the clip stays one
/// file.
public extension CameraModel {
    /// The live region's announcer in production: a VoiceOver announcement (SwiftUI has no live-region trait).
    static let postAnnouncement: @MainActor (String) -> Void = { text in
        AccessibilityNotification.Announcement(text).post()
    }

    /// The notifications that stop a clip and keep it: the app resigning active and the capture session interrupted.
    static var interruptionNotifications: [Notification.Name] {
        #if os(iOS)
            [UIApplication.willResignActiveNotification, AVCaptureSession.wasInterruptedNotification]
        #else
            []
        #endif
    }

    /// Photo mode's hold on the shutter began: records for as long as it is held.
    func holdBegan() async {
        guard mode == .photo, recordingPhase == .idle else { return }
        await startRecording(held: true)
    }

    /// The hold was released: the clip stops and goes to review.
    func holdEnded() async {
        guard recordingPhase != .idle else { return }
        await stopRecording()
    }

    /// An interruption while recording: the clip stops at once and is kept (`recordingStopTask` carries the stop). The
    /// first clip's microphone prompt also makes the app resign active; that is not an interruption.
    func interrupted() {
        guard !askingMicrophone else { return }
        _ = beginStop()
    }
}

extension CameraModel {
    /// Starts a clip into a fresh protected file (`held`: Photo mode's hold). A refused or failed start opens nothing
    /// and shows the clip's failure.
    func startRecording(held: Bool = false) async {
        guard permission == .authorized, review == nil, !isCapturing, !isWriting, isOpen, recordingPhase == .idle
        else { return }
        recordingPhase = .starting
        stopRequested = false
        clearCaptureFailure()
        let token = session
        askingMicrophone = true
        let audio = await microphoneAllowed()
        askingMicrophone = false
        let store = store
        var reserved: URL?
        do {
            let url = try await Task.detached { try store.reserveMovie() }.value
            reserved = url
            guard isCurrent(token) else {
                recordingPhase = .idle
                return
            }
            try await capture.startRecording(
                to: url, settings: .standard, torch: CameraFlashPolicy.recordingTorch(flash), audio: audio
            )
        } catch {
            recordingPhase = .idle
            await Self.remove(reserved)
            if isCurrent(token) {
                showCaptureFailure(recording: true)
            }
            return
        }
        guard isCurrent(token) else {
            // The sheet closed while the clip started: finish it and delete it, like every capture a close discards —
            // the reserved file too when the finish fails.
            _ = try? await capture.stopRecording()
            await Self.remove(reserved)
            recordingPhase = .idle
            return
        }
        if stopRequested {
            // The hold ended while the clip was starting (the first clip's microphone prompt cancels the touch): it has
            // no meaningful clip — on a device no frame has arrived yet — so it is cancelled silently.
            await cancelRecording(file: reserved)
            return
        }
        recordingFile = reserved
        recordingPhase = .recording
        recordingElapsed = 0
        recordsWithoutSound = !audio
        isRecordingHeld = held
        isRecording = true
        announce(CameraPresenter.recordingStarted)
        startClock()
    }

    /// Stops the clip and waits for review (while it is still starting, cancels it silently as soon as it started).
    func stopRecording() async {
        await beginStop()?.value
    }

    /// Moves a recording clip to stopping at once — the timer and hint return to idle and "Recording stopped" is
    /// announced — and starts finishing it; returns that stop (nil when nothing records).
    @discardableResult
    func beginStop() -> Task<Void, Never>? {
        switch recordingPhase {
        case .idle:
            return nil
        case .starting:
            stopRequested = true
            return nil
        case .stopping:
            return recordingStopTask
        case .recording:
            break
        }
        recordingPhase = .stopping
        recordingTask?.cancel()
        recordingTask = nil
        let seconds = recordingElapsed
        let file = recordingFile
        recordingFile = nil
        isRecording = false
        isRecordingHeld = false
        announce(CameraPresenter.recordingStopped)
        let token = session
        let task = Task { await self.finishClip(seconds: seconds, file: file, token: token) }
        recordingStopTask = task
        return task
    }

    /// The sheet is closing: a recording clip is stopped and deleted at once — never adopted, never announced; a clip
    /// already stopping is discarded by its own finish (the session changed); a starting one by `startRecording`.
    func abandonRecording() async {
        switch recordingPhase {
        case .recording:
            recordingPhase = .stopping
            recordingTask?.cancel()
            recordingTask = nil
            let file = recordingFile
            recordingFile = nil
            isRecording = false
            isRecordingHeld = false
            await cancelRecording(file: file)
        case .stopping:
            await recordingStopTask?.value
        case .idle, .starting:
            break
        }
    }

    /// Stops the device's clip and deletes its file with no review, no failure line and no announcement, then
    /// returns the controller to idle.
    private func cancelRecording(file: URL?) async {
        _ = try? await capture.stopRecording()
        await Self.remove(file)
        recordingPhase = .idle
        stopRequested = false
        recordingElapsed = 0
        recordsWithoutSound = false
    }

    /// Asks the device for the finished file, keeps it in the store and opens review — unless the sheet closed, which
    /// deletes it. A failure deletes the partly written `file` and shows the clip's failure line.
    private func finishClip(seconds: Int, file: URL?, token: Int) async {
        isWriting = true
        defer {
            isWriting = false
            recordingPhase = .idle
            recordingElapsed = 0
            recordsWithoutSound = false
        }
        let store = store
        do {
            let url = try await capture.stopRecording()
            let clip = try await Task.detached { try store.adoptMovie(at: url, seconds: seconds) }.value
            guard isCurrent(token) else {
                await Task.detached { store.discard(clip) }.value
                return
            }
            review = clip
            clearQRChip()
        } catch {
            await Self.remove(file)
            if isCurrent(token) {
                showCaptureFailure(recording: true)
            }
        }
    }

    /// Flash changed: mid-clip (or while it starts) the current Flash's torch is queued behind the torch write in
    /// flight, so the device ends on the newest choice; with nothing recording nothing is sent.
    func recordingFlashChanged() {
        guard recordingPhase == .starting || recordingPhase == .recording else { return }
        let torch = CameraFlashPolicy.recordingTorch(flash)
        let previous = recordingTorchTask
        let capture = capture
        recordingTorchTask = Task {
            await previous?.value
            await capture.setRecordingTorch(torch)
        }
    }

    /// Deletes a clip's file off the main actor (nothing when there is none).
    private static func remove(_ file: URL?) async {
        guard let file else { return }
        await Task.detached { try? FileManager.default.removeItem(at: file) }.value
    }

    /// The recording clock: one `tick` per second; announces the warning at 00:50 and stops the clip at 01:00.
    private func startClock() {
        recordingTask?.cancel()
        let tick = tick
        recordingTask = Task { [weak self] in
            while !Task.isCancelled {
                await tick(CameraRecording.tick)
                guard !Task.isCancelled, let self, recordingPhase == .recording else { return }
                recordingElapsed += 1
                if let line = CameraPresenter.recordingAnnouncement(elapsed: recordingElapsed) {
                    announce(line)
                }
                if recordingElapsed >= CameraRecording.limitSeconds {
                    beginStop()
                    return
                }
            }
        }
    }

    /// Microphone access for this clip: asked only while undecided (so only on the first video), never re-asked.
    private func microphoneAllowed() async -> Bool {
        switch microphone.status() {
        case .authorized:
            true
        case .notDetermined:
            await microphone.request()
        case .denied:
            false
        }
    }

    /// Starts listening for the interruptions that stop a clip (while the sheet is open).
    func observeInterruptions() {
        stopObservingInterruptions()
        interruptionObservers = interruptionNames.map { name in
            notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.interrupted() }
                } else {
                    Task { @MainActor in self?.interrupted() }
                }
            }
        }
    }

    func stopObservingInterruptions() {
        for observer in interruptionObservers {
            notifications.removeObserver(observer)
        }
        interruptionObservers = []
    }
}
