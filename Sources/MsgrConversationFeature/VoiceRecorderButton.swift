import MsgrDesign
import SwiftUI
#if os(iOS)
    import AVFoundation
#endif

/// Record voice message (MSGR-5.5-IOS): hold to record, slide up past `lockDistance` to lock (recording continues
/// hands-free and the button becomes Send), release to send; while locked, Cancel discards. A 44 pt `accent` button,
/// like Send.
struct VoiceRecorderButton: View {
    @Bindable var model: ConversationModel
    @GestureState private var isHolding = false

    /// How far up the finger must slide to lock the recording.
    static let lockDistance = ConversationStyle.minHitTarget * 1.5

    var body: some View {
        switch model.recording {
        case .locked:
            HStack(spacing: ConversationStyle.composerGap) {
                button(systemName: "xmark", label: "Cancel recording", identifier: "conversation-cancel-recording") {
                    model.cancelRecording()
                }
                button(systemName: "arrow.up", label: "Send voice message", identifier: "conversation-send-voice") {
                    model.finishRecording()
                }
            }
        case .idle, .recording, .sending:
            holdToRecord
        }
    }

    private var holdToRecord: some View {
        glyph(model.recording == .recording ? "mic.fill" : "mic")
            .msgrPressFill(ConversationStyle.sendFill, in: fillShape, isPressed: isHolding)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isHolding) { _, isHolding, _ in
                        isHolding = true
                    }
                    .onChanged { value in
                        if model.recording == .idle {
                            model.beginRecording()
                        } else if value.translation.height < -Self.lockDistance {
                            model.lockRecording()
                        }
                    }
                    .onEnded { _ in
                        if model.recording == .recording {
                            model.finishRecording()
                        }
                    }
            )
            .disabled(model.recording == .sending)
            .accessibilityElement()
            .accessibilityLabel("Record voice message")
            .accessibilityHint("Hold to record, slide up to lock, release to send")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                // VoiceOver: one activation starts a locked recording; Send or Cancel then appear.
                model.beginRecording()
                model.lockRecording()
            }
            .accessibilityIdentifier("conversation-record-voice")
    }

    private func button(
        systemName: String,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            glyph(systemName)
                .msgrPressFill(ConversationStyle.sendFill, in: fillShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func glyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .frame(width: ConversationStyle.iconSize, height: ConversationStyle.iconSize)
            .foregroundStyle(ConversationStyle.sendForeground)
            .frame(width: ConversationStyle.sendButtonSize, height: ConversationStyle.sendButtonSize)
            .contentShape(Rectangle())
    }

    private var fillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
    }
}

#if os(iOS)
    /// The live voice recorder: `AVAudioRecorder` on an `AVAudioSession` `.record` session, AAC
    /// (`kAudioFormatMPEG4AAC`)
    /// in an `.m4a`, written into a temp directory created with `.complete` file protection (new files inherit it), and
    /// deleted after the send (`discard`) or on `cancel`. Asks for microphone permission on the first start.
    ///
    /// `@unchecked Sendable` because the lock guards the one mutable slot.
    public final class AudioVoiceRecorder: VoiceRecording, @unchecked Sendable {
        private let lock = NSLock()
        private var recorder: AVAudioRecorder?

        public init() {}

        public func start() async throws {
            guard await AVAudioApplication.requestRecordPermission() else { throw RecorderError.permissionDenied }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            let url = try Self.directory().appendingPathComponent("\(UUID().uuidString.lowercased()).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            guard recorder.record() else { throw RecorderError.couldNotRecord }
            lock.withLock { self.recorder = recorder }
        }

        public func stop() async -> RecordedVoice? {
            guard let recorder = lock.withLock({ () -> AVAudioRecorder? in
                defer { self.recorder = nil }
                return self.recorder
            }) else { return nil }
            let duration = Int64((recorder.currentTime * 1000).rounded())
            recorder.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            let url = recorder.url
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            guard let size, size > 0 else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return RecordedVoice(url: url, durationMs: duration, byteCount: size)
        }

        public func cancel() async {
            if let voice = await stop() {
                await discard(voice)
            }
        }

        public func discard(_ voice: RecordedVoice) async {
            try? FileManager.default.removeItem(at: voice.url)
        }

        /// `tmp/msgr-voice`, created with `.complete` protection.
        private static func directory() throws -> URL {
            let directory = AttachmentScratch.directory(AttachmentScratch.voiceName)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            return directory
        }

        enum RecorderError: Error {
            case permissionDenied
            case couldNotRecord
        }
    }
#endif
