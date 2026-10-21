#if os(iOS)
    import AVFoundation
    import Foundation
    import MsgrCore
    import SwiftUI
    @preconcurrency import WebRTC

    /// One video call's camera (MSGR-8.4-IOS): the local `RTCVideoTrack`, its source and the ONE
    /// `RTCCameraVideoCapturer` feeding it. `stop` waits until the capture session released the device, so a hangup
    /// followed by a new call never holds two capture sessions.
    ///
    /// `start`, `stop`, `select` and `close` may overlap (the peer connection is not actor-isolated, so a hangup's
    /// `close` can run while a `start` is still discovering the device). The lock therefore orders every capturer
    /// call: `startCapture` and `stopCapture` are only ENQUEUED under it (both return at once and run on the
    /// capturer's serial session queue), and a start enqueues only while the `generation` it was issued under is still
    /// current. A `stop` or `close` that wins the lock bumps the generation, so a start it overtook never reaches the
    /// capturer; one that loses the lock enqueues its stop AFTER that start, so the session queue stops the camera
    /// last. Either way no capture session outlives a stop, and nothing starts after `close`.
    final class WebRTCVideoCapture: @unchecked Sendable {
        let track: RTCVideoTrack
        private let capturer: RTCCameraVideoCapturer
        private let lock = NSLock()
        private var facing: CameraFacing = .front
        private var running = false
        private var closed = false
        /// Bumped by every start, stop, select and close; a capture enqueues only under its own generation.
        private var generation = 0

        init(source: RTCVideoSource, track: RTCVideoTrack) {
            self.track = track
            capturer = RTCCameraVideoCapturer(delegate: source)
        }

        /// Enables the track and starts capturing from the selected camera; returns whether the capture is live
        /// (MSGR-11.42-IOS). While already running it stays live (`true`); once closed nothing starts (`false`). When
        /// no camera matches the selected position or it has no usable format, the start is rolled back — track
        /// disabled, not running, so a later `start` tries again — and `false` is returned; a stop, close or newer
        /// start / select that bumped the generation meanwhile owns the state and is left untouched.
        func start() async -> Bool {
            let issued: (facing: CameraFacing, generation: Int)? = lock.withLock {
                guard !running, !closed else { return nil }
                running = true
                generation += 1
                track.isEnabled = true
                return (facing, generation)
            }
            guard let issued else {
                return lock.withLock { running && !closed }
            }
            let started = await capture(from: issued.facing, generation: issued.generation)
            return lock.withLock {
                guard generation == issued.generation else { return running && !closed }
                if !started {
                    running = false
                    track.isEnabled = false
                }
                return started
            }
        }

        /// Disables the track and stops capturing, releasing the camera (no-op while stopped).
        func stop() async {
            await halt(closing: false)
        }

        /// The connection's teardown: stops like `stop`, and no later `start` or `select` reaches the camera.
        func close() async {
            await halt(closing: true)
        }

        /// Selects the capture camera; a running capturer switches to it at once.
        func select(_ next: CameraFacing) async {
            let issued: Int? = lock.withLock {
                defer { facing = next }
                guard running, !closed, facing != next else { return nil }
                generation += 1
                return generation
            }
            guard let issued else { return }
            // A camera that cannot be switched to leaves the running capture on the previous one.
            _ = await capture(from: next, generation: issued)
        }

        private func halt(closing: Bool) async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let enqueued: Bool = lock.withLock {
                    if closing {
                        closed = true
                    }
                    generation += 1
                    track.isEnabled = false
                    guard running else { return false }
                    running = false
                    capturer.stopCapture { continuation.resume() }
                    return true
                }
                if !enqueued {
                    continuation.resume()
                }
            }
        }

        /// Starts the capturer on `facing`'s camera under generation `issued`. Returns `false` when there is nothing to
        /// capture from — no device at that position, or no usable format — or the capture session refused to start,
        /// so the caller never reports a camera that never started (MSGR-11.42-IOS); `true` once it started, or when a
        /// newer stop / start / select overtook it (that one owns the state).
        private func capture(from facing: CameraFacing, generation issued: Int) async -> Bool {
            let position: AVCaptureDevice.Position = facing == .front ? .front : .back
            guard let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == position }),
                  let format = Self.format(for: device) else { return false }
            let fps = Self.frameRate(for: format)
            return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let enqueued: Bool = lock.withLock {
                    // A stop, close or newer start / select since this one was issued: never reach the capturer.
                    guard running, !closed, generation == issued else { return false }
                    capturer.startCapture(with: device, format: format, fps: fps) { error in
                        continuation.resume(returning: error == nil)
                    }
                    return true
                }
                if !enqueued {
                    continuation.resume(returning: true)
                }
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
