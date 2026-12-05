#if os(iOS)
    import AVFoundation

    /// Microphone access through AVFoundation (MSGR-31.4-IOS): asked only when the first clip starts.
    public struct LiveMicrophoneAuthorization: MicrophoneAuthorizing {
        public init() {}

        public func status() -> CameraPermission {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: .authorized
            case .notDetermined: .notDetermined
            default: .denied
            }
        }

        public func request() async -> Bool {
            await AVCaptureDevice.requestAccess(for: .audio)
        }
    }

    /// MSGR-31.4-IOS: recording on the ONE session. A clip is an `AVAssetWriter` fed by video (and, with microphone
    /// access, audio) data outputs on the session's serial queue — never `AVCaptureMovieFileOutput`, whose file ends
    /// when the camera input is swapped: here a flip only swaps the input under the same writer, so the clip stays ONE
    /// continuous file. The writer takes `CameraRecordingSettings.standard` as is (≤ 1920 × 1080, 30 fps, ≤ 10 Mbit/s);
    /// Flash On lights the rear camera's torch while recording. Nothing is logged; the file is the store's.
    extension LiveCameraCapture {
        public func startRecording(
            to url: URL, settings: CameraRecordingSettings, torch: Bool, audio: Bool
        ) async throws {
            try await onQueue { [self] in
                try beginRecording(to: url, settings: settings, torch: torch, audio: audio)
            }
        }

        public func stopRecording() async throws -> URL {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard let recorder else {
                        continuation.resume(throwing: CameraCaptureError.noClip)
                        return
                    }
                    self.recorder = nil
                    detachRecordingOutputs()
                    recorder.finish { result in continuation.resume(with: result) }
                }
            }
        }

        /// Flash changed mid-clip: relights (or darkens) the rear torch on the camera recording now. Nothing records,
        /// nothing changes; `applyRecordingDevice` keeps a front camera dark.
        public func setRecordingTorch(_ on: Bool) async {
            try? await onQueue { [self] in
                guard recorder != nil else { return }
                wantsTorch = on
                applyRecordingDevice()
            }
        }

        /// Adds the data outputs (and the microphone) under one configuration and starts the writer. Call only on
        /// `queue`; any failure removes what was added.
        private func beginRecording(
            to url: URL, settings: CameraRecordingSettings, torch: Bool, audio: Bool
        ) throws {
            guard recorder == nil else { throw CameraCaptureError.unavailable }
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            do {
                if session.canSetSessionPreset(.hd1920x1080) {
                    session.sessionPreset = .hd1920x1080
                }
                let video = AVCaptureVideoDataOutput()
                video.alwaysDiscardsLateVideoFrames = false
                guard session.canAddOutput(video) else { throw CameraCaptureError.unavailable }
                session.addOutput(video)
                videoDataOutput = video
                if audio {
                    attachMicrophone()
                }
                let next = try MovieRecorder(url: url, settings: settings, audio: audioDataOutput != nil)
                video.setSampleBufferDelegate(next, queue: queue)
                audioDataOutput?.setSampleBufferDelegate(next, queue: queue)
                recorder = next
                wantsTorch = torch
                orientVideoConnection()
                applyRecordingDevice()
            } catch {
                recorder = nil
                detachRecordingOutputs()
                throw error
            }
        }

        /// The microphone input and audio output; without either the clip simply has no audio track.
        private func attachMicrophone() {
            guard let device = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input)
            else { return }
            session.addInput(input)
            microphoneInput = input
            let output = AVCaptureAudioDataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                audioDataOutput = output
            }
        }

        /// Removes everything recording added and returns the session to photos. Call only on `queue`.
        private func detachRecordingOutputs() {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if let videoDataOutput {
                session.removeOutput(videoDataOutput)
            }
            if let audioDataOutput {
                session.removeOutput(audioDataOutput)
            }
            if let microphoneInput {
                session.removeInput(microphoneInput)
            }
            videoDataOutput = nil
            audioDataOutput = nil
            microphoneInput = nil
            if let device = input?.device {
                setTorch(false, device: device)
            }
            wantsTorch = false
            if session.canSetSessionPreset(.photo) {
                session.sessionPreset = .photo
            }
        }

        /// The recorded frames upright in portrait (the writer's frame is `shortEdge` × `longEdge`). Call on `queue`.
        func orientVideoConnection() {
            guard let connection = videoDataOutput?.connection(with: .video),
                  connection.isVideoRotationAngleSupported(90)
            else { return }
            connection.videoRotationAngle = 90
        }

        /// 30 fps and the torch (Flash On, rear camera only) on the camera recording now. Call only on `queue`.
        func applyRecordingDevice() {
            guard let device = input?.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let frames = Double(CameraRecordingSettings.standard.framesPerSecond)
            let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= frames && frames <= $0.maxFrameRate
            }
            if supported {
                let duration = CMTime(value: 1, timescale: CMTimeScale(frames))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
            if device.hasTorch, device.isTorchModeSupported(.on) {
                device.torchMode = wantsTorch && device.position == .back ? .on : .off
            }
        }

        /// Lights or darkens `device`'s torch (off before a flip removes it, and when a clip ends). Call only on
        /// `queue`.
        func setTorch(_ lit: Bool, device: AVCaptureDevice) {
            let mode: AVCaptureDevice.TorchMode = lit ? .on : .off
            guard device.hasTorch, device.torchMode != mode, device.isTorchModeSupported(mode),
                  (try? device.lockForConfiguration()) != nil
            else { return }
            defer { device.unlockForConfiguration() }
            device.torchMode = mode
        }
    }

    /// Both sample-buffer delegates one writer serves.
    typealias MovieRecorderDelegates = AVCaptureAudioDataOutputSampleBufferDelegate
        & AVCaptureVideoDataOutputSampleBufferDelegate

    /// One clip's writer: started on the first video frame, fed every frame (and audio sample) on the session's queue,
    /// finished once. Touched only on that queue until `finish` hands the file back.
    final class MovieRecorder: NSObject, MovieRecorderDelegates, @unchecked Sendable {
        private let writer: AVAssetWriter
        private let videoInput: AVAssetWriterInput
        private let audioInput: AVAssetWriterInput?
        private let url: URL
        private var started = false
        private var finished = false

        init(url: URL, settings: CameraRecordingSettings, audio: Bool) throws {
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings.videoOutputSettings())
            videoInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(videoInput) else { throw CameraCaptureError.unavailable }
            writer.add(videoInput)
            if audio {
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings.audioOutputSettings())
                input.expectsMediaDataInRealTime = true
                if writer.canAdd(input) {
                    writer.add(input)
                    audioInput = input
                } else {
                    audioInput = nil
                }
            } else {
                audioInput = nil
            }
            self.url = url
            super.init()
        }

        func captureOutput(
            _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection
        ) {
            guard !finished else { return }
            if output is AVCaptureAudioDataOutput {
                guard started, let audioInput, audioInput.isReadyForMoreMediaData else { return }
                audioInput.append(sampleBuffer)
                return
            }
            if !started {
                // A failed start leaves the writer `.failed`; later frames return here, never restarting it.
                guard MovieWriterStart.start(writer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                else { return }
                started = true
            }
            if videoInput.isReadyForMoreMediaData {
                videoInput.append(sampleBuffer)
            }
        }

        /// Finishes the file: its URL once written, or a failure (no frame ever arrived, or the writer failed).
        func finish(_ completion: @escaping @Sendable (Result<URL, Error>) -> Void) {
            finished = true
            guard started, writer.status == .writing else {
                completion(.failure(CameraCaptureError.noClip))
                return
            }
            videoInput.markAsFinished()
            audioInput?.markAsFinished()
            writer.finishWriting { [self] in
                completion(writer.status == .completed ? .success(url) : .failure(CameraCaptureError.noClip))
            }
        }
    }
#endif
