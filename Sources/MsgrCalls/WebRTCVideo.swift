#if os(iOS)
    import AVFoundation
    import Foundation
    import MsgrCore
    import SwiftUI
    @preconcurrency import WebRTC

    /// One video call's camera (MSGR-8.4-IOS): the local `RTCVideoTrack`, its source and the ONE
    /// `RTCCameraVideoCapturer` feeding it. The lock guards the running / facing state (the coordinator drives
    /// one video step at a time); `stop` waits until the capture session released the device, so a hangup
    /// followed by a new call never holds two capture sessions.
    final class WebRTCVideoCapture: @unchecked Sendable {
        let track: RTCVideoTrack
        private let capturer: RTCCameraVideoCapturer
        private let lock = NSLock()
        private var facing: CameraFacing = .front
        private var running = false

        init(source: RTCVideoSource, track: RTCVideoTrack) {
            self.track = track
            capturer = RTCCameraVideoCapturer(delegate: source)
        }

        /// Enables the track and starts capturing from the selected camera (no-op while already running).
        func start() async {
            let facing: CameraFacing? = lock.withLock {
                guard !running else { return nil }
                running = true
                return self.facing
            }
            guard let facing else { return }
            track.isEnabled = true
            await capture(from: facing)
        }

        /// Disables the track and stops capturing, releasing the camera (no-op while stopped).
        func stop() async {
            let wasRunning = lock.withLock {
                defer { running = false }
                return running
            }
            track.isEnabled = false
            guard wasRunning else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                capturer.stopCapture { continuation.resume() }
            }
        }

        /// Selects the capture camera; a running capturer switches to it at once.
        func select(_ next: CameraFacing) async {
            let restart = lock.withLock {
                defer { facing = next }
                return running && facing != next
            }
            guard restart else { return }
            await capture(from: next)
        }

        private func capture(from facing: CameraFacing) async {
            let position: AVCaptureDevice.Position = facing == .front ? .front : .back
            guard let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == position }),
                  let format = Self.format(for: device) else { return }
            let fps = Self.frameRate(for: format)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                capturer.startCapture(with: device, format: format, fps: fps) { _ in continuation.resume() }
            }
        }

        /// The largest format no wider than 1280 px (a 720p call frame), else the device's first.
        private static func format(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
            let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
            let fitting = formats.filter { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <= 1280 }
            return fitting.max { lhs, rhs in
                CMVideoFormatDescriptionGetDimensions(lhs.formatDescription).width
                    < CMVideoFormatDescriptionGetDimensions(rhs.formatDescription).width
            } ?? formats.first
        }

        /// At most 30 fps, within what the format supports.
        private static func frameRate(for format: AVCaptureDevice.Format) -> Int {
            let maximum = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
            return Int(min(30, maximum))
        }
    }

    /// The tracks the call screen renders (MSGR-8.4-IOS): the active video call's local camera track and the peer's
    /// incoming track, published by the connection that owns them and cleared when it closes — which detaches every
    /// renderer, so no renderer outlives its call. Main-actor state; connections publish from any thread.
    @MainActor
    final class WebRTCVideoTracks {
        static let shared = WebRTCVideoTracks()

        private(set) var owner: UUID?
        private(set) var local: RTCVideoTrack?
        private(set) var remote: RTCVideoTrack?
        private var observers: [UUID: @MainActor () -> Void] = [:]

        /// Hands the tracks to the main actor; WebRTC's tracks are thread-safe Objective-C objects.
        private struct Tracks: @unchecked Sendable {
            let local: RTCVideoTrack
            let remote: RTCVideoTrack?
        }

        nonisolated static func publish(owner: UUID, local: RTCVideoTrack, remote: RTCVideoTrack?) {
            let tracks = Tracks(local: local, remote: remote)
            Task { @MainActor in
                shared.owner = owner
                shared.local = tracks.local
                shared.remote = tracks.remote
                shared.notify()
            }
        }

        nonisolated static func clear(owner: UUID) {
            Task { @MainActor in
                guard shared.owner == owner else { return }
                shared.owner = nil
                shared.local = nil
                shared.remote = nil
                shared.notify()
            }
        }

        func observe(_ observer: @escaping @MainActor () -> Void) -> UUID {
            let id = UUID()
            observers[id] = observer
            return id
        }

        func stopObserving(_ id: UUID) {
            observers[id] = nil
        }

        private func notify() {
            for observer in observers.values {
                observer()
            }
        }
    }

    /// A video call tile's renderer (MSGR-8.4-IOS): an `RTCMTLVideoView` showing the active call's local camera
    /// (`local: true`, the self-view) or the peer's video. It follows `WebRTCVideoTracks`, adding itself to the current
    /// track and removing itself when the track changes, the call closes, or the view goes away. The app hands it to
    /// the call screen as `CallVideoSurface`; the screen never imports WebRTC. Keeps no frame.
    public struct WebRTCVideoView: UIViewRepresentable {
        let local: Bool

        public init(local: Bool) {
            self.local = local
        }

        public func makeUIView(context: Context) -> RTCMTLVideoView {
            let view = RTCMTLVideoView(frame: .zero)
            view.videoContentMode = .scaleAspectFill
            view.isUserInteractionEnabled = false
            context.coordinator.attach(view)
            return view
        }

        public func updateUIView(_: RTCMTLVideoView, context _: Context) {}

        public static func dismantleUIView(_: RTCMTLVideoView, coordinator: Renderer) {
            coordinator.detach()
        }

        public func makeCoordinator() -> Renderer {
            Renderer(local: local)
        }

        /// Keeps one view attached to the current track of its feed.
        @MainActor
        public final class Renderer {
            private let local: Bool
            private weak var view: RTCMTLVideoView?
            private var track: RTCVideoTrack?
            private var token: UUID?

            init(local: Bool) {
                self.local = local
            }

            func attach(_ view: RTCMTLVideoView) {
                self.view = view
                token = WebRTCVideoTracks.shared.observe { [weak self] in self?.refresh() }
                refresh()
            }

            func detach() {
                if let token {
                    WebRTCVideoTracks.shared.stopObserving(token)
                }
                token = nil
                if let view {
                    track?.remove(view)
                }
                track = nil
            }

            private func refresh() {
                guard let view else { return }
                let tracks = WebRTCVideoTracks.shared
                let next = local ? tracks.local : tracks.remote
                guard next !== track else { return }
                track?.remove(view)
                track = next
                next?.add(view)
            }
        }
    }
#endif
