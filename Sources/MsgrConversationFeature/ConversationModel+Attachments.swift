import Foundation
import MsgrCore

/// Where the voice recorder is (MSGR-5.5-IOS): hold the button to record, slide up to lock, release (or tap Send
/// while locked) to send.
public enum RecordingState: Equatable, Sendable {
    case idle
    /// Recording while the button is held.
    case recording
    /// Recording hands-free after the slide up.
    case locked
    /// Stopped; the recording is being sealed and sent.
    case sending
}

/// One finished recording: an AAC `.m4a` in a protected temp file, and its length.
public struct RecordedVoice: Equatable, Sendable {
    public let url: URL
    public let durationMs: Int64
    public let byteCount: Int64

    public init(url: URL, durationMs: Int64, byteCount: Int64) {
        self.url = url
        self.durationMs = durationMs
        self.byteCount = byteCount
    }
}

/// Records voice messages. The live one (iOS) is `AudioVoiceRecorder` (AVAudioRecorder, AAC in `.m4a`); tests inject a
/// fake. Implementations delete what they recorded in `discard` and `cancel`.
public protocol VoiceRecording: Sendable {
    /// Starts recording; throws when the microphone is unavailable or permission was refused.
    func start() async throws
    /// Stops and returns the recording; nil when nothing usable was recorded.
    func stop() async -> RecordedVoice?
    /// Stops and deletes the recording.
    func cancel() async
    /// Deletes a recording `stop` returned (after it was sent).
    func discard(_ voice: RecordedVoice) async
}

/// The view-once photo on screen.
public struct ViewOncePresentation: Equatable, Sendable {
    public let messageID: String
    public let imageData: Data
}

struct AttachmentActivity {
    var isPreparingPhoto = false
    var sendingPhoto: AttachmentDraft?
    var showsSendingPhoto = false
    var isPreparingVideo = false
    var sendingVideos = 0
    var isFetchingPendingDownloads = false
    var notice: String?
}

/// The conversation screen's attachment behaviour (MSGR-5.5-IOS). Nothing here reaches the network except through
/// `ConversationMessaging`, decrypts except through `ConversationAttachmentAccess`, or logs.
public extension ConversationModel {
    /// The shortest recording that is sent; anything shorter is discarded (a tap, not a message).
    static let minimumRecording: Int64 = 500

    /// The most recent attachment notice. A new pick or send clears it.
    internal(set) var attachmentNotice: String? {
        get { attachmentActivity.notice }
        set { attachmentActivity.notice = newValue }
    }

    // MARK: - Picking and sending

    internal var attachmentPreviewDraft: AttachmentDraft? {
        let activity = attachmentActivity
        return attachmentDraft ?? (activity.showsSendingPhoto ? activity.sendingPhoto : nil)
    }

    /// A file was picked: show it in the preview sheet (View once off).
    func pickAttachment(_ draft: AttachmentDraft) {
        attachmentDraft = draft
        attachmentViewOnce = false
        attachmentNotice = nil
    }

    /// The preview sheet was dismissed without sending.
    func cancelAttachment() {
        attachmentDraft?.discardOwnedFile()
        attachmentDraft = nil
        attachmentViewOnce = false
        attachmentActivity.showsSendingPhoto = false
    }

    /// Keeps a photo preview available while it sends. Leaving the preview does not cancel the send.
    func sendAttachment() {
        guard var draft = attachmentDraft, attachmentActivity.sendingPhoto == nil else { return }
        draft.viewOnce = draft.isImage && attachmentViewOnce
        let showsProgress = draft.isImage && AttachmentLimits.fits(plaintextCount: draft.byteCount)
        if showsProgress {
            attachmentActivity.sendingPhoto = draft
            attachmentActivity.showsSendingPhoto = true
        }
        attachmentDraft = nil
        attachmentViewOnce = false
        send(draft) { [weak self] in
            draft.discardOwnedFile()
            if showsProgress {
                self?.attachmentActivity.showsSendingPhoto = false
                self?.attachmentActivity.sendingPhoto = nil
            }
        }
    }

    /// The videos-only picker sends as soon as a clip has been copied out of Photos.
    func sendPickedVideo(_ draft: AttachmentDraft) {
        attachmentActivity.sendingVideos += 1
        send(draft) { [weak self] in
            draft.discardOwnedFile()
            self?.attachmentActivity.sendingVideos -= 1
        }
    }

    /// Refuses a file over the cap here; otherwise hands it to the messaging layer and shows what a refusal means.
    /// `completion` runs once the send finished (sent or not).
    internal func send(_ draft: AttachmentDraft, completion: @escaping @MainActor () async -> Void) {
        sendFailed = false
        guard AttachmentLimits.fits(plaintextCount: draft.byteCount) else {
            attachmentNotice = ConversationPresenter.tooLargeText
            Task { await completion() }
            return
        }
        attachmentNotice = nil
        let messaging = messaging
        let conversationID = conversationID
        Task { [weak self] in
            do {
                try await messaging.sendAttachment(conversationID: conversationID, draft: draft)
            } catch let refusal as AttachmentSendRefusal {
                self?.show(refusal)
            } catch {
                self?.sendFailed = true
            }
            await completion()
        }
    }

    private func show(_ refusal: AttachmentSendRefusal) {
        switch refusal {
        case .tooLarge: attachmentNotice = ConversationPresenter.tooLargeText
        case let .rateLimited(retryAfter): attachmentNotice = ConversationPresenter
            .rateLimitedText(retryAfter: retryAfter)
        case .failed: sendFailed = true
        }
    }

    // MARK: - Voice recording

    /// The record button went down.
    func beginRecording() {
        guard recording == .idle, let recorder else { return }
        recording = .recording
        attachmentNotice = nil
        recordingStart = Task { [weak self] in
            do {
                try await recorder.start()
            } catch {
                guard let self, recording == .recording || recording == .locked else { return }
                recording = .idle
                attachmentNotice = ConversationPresenter.microphoneUnavailableText
            }
        }
    }

    /// The finger slid up while recording: keep recording hands-free.
    func lockRecording() {
        guard recording == .recording else { return }
        recording = .locked
    }

    /// Release (or Send while locked): stop and send the recording, then delete it.
    func finishRecording() {
        guard recording == .recording || recording == .locked, let recorder else { return }
        recording = .sending
        let pendingStart = recordingStart
        Task { [weak self] in
            await pendingStart?.value
            guard let voice = await recorder.stop() else {
                self?.recording = .idle
                return
            }
            guard voice.durationMs >= Self.minimumRecording, let self else {
                await recorder.discard(voice)
                self?.recording = .idle
                return
            }
            let draft = AttachmentDraft(
                content: .file(voice.url),
                contentType: "audio/mp4",
                fileName: nil,
                byteCount: voice.byteCount,
                durationMs: voice.durationMs
            )
            send(draft) { [weak self] in
                await recorder.discard(voice)
                self?.recording = .idle
            }
        }
    }

    /// The finger slid away (or Cancel while locked): stop and delete the recording.
    func cancelRecording() {
        guard recording == .recording || recording == .locked, let recorder else { return }
        recording = .idle
        let pendingStart = recordingStart
        Task {
            await pendingStart?.value
            await recorder.cancel()
        }
    }

    // MARK: - Voice playback

    /// The chip's speed for `messageID` (1x until tapped).
    func speed(for messageID: String) -> PlaybackSpeed {
        playbackSpeeds[messageID] ?? .normal
    }

    /// The chip was tapped: 1x → 1.5x → 2x → 1x.
    func cycleSpeed(messageID: String) {
        playbackSpeeds[messageID] = speed(for: messageID).next
    }

    /// The bars to draw for `messageID`: the stored ones, else those computed this session, else nil.
    func waveform(for messageID: String) -> [UInt8]? {
        let stored = rows.first { $0.id == messageID }?.attachments.lazy.compactMap { content -> [UInt8]? in
            guard case let .voice(_, waveform) = content.kind else { return nil }
            return waveform
        }.first
        return stored ?? waveforms[messageID]
    }

    /// Computes (once) and caches `messageID`'s bars when they are not known yet.
    func loadWaveform(messageID: String) {
        guard waveform(for: messageID) == nil else { return }
        let access = attachmentAccess
        Task { [weak self] in
            guard let bars = try? await access.waveform(messageID: messageID) else { return }
            self?.waveforms[messageID] = bars
        }
    }

    // MARK: - Files

    /// The decrypted bytes of an image, for its thumbnail; nil when unavailable.
    func imageData(messageID: String, position: Int) async -> Data? {
        try? await attachmentAccess.imageData(messageID: messageID, position: position)
    }

    /// A protected temp file of the attachment, for Quick Look or the player; give it back with `closeFile`.
    func openFile(messageID: String, position: Int) async -> URL? {
        guard let url = try? await attachmentAccess.openTempFile(messageID: messageID, position: position) else {
            attachmentNotice = ConversationPresenter.unavailableText
            return nil
        }
        return url
    }

    /// Deletes a temp file `openFile` returned.
    func closeFile(_ url: URL) {
        let access = attachmentAccess
        Task { await access.closeTempFile(url) }
    }

    // MARK: - View once

    /// Opens an incoming, not yet opened view-once photo full-screen, consuming it as it opens (the access layer
    /// deletes the file, then marks it consumed, before the bytes are shown). Anything else is ignored.
    func openViewOnce(messageID: String) {
        guard viewOnce == nil,
              let row = rows.first(where: { $0.id == messageID }),
              row.attachments.contains(where: { $0.kind == .viewOnce(openable: true) })
        else { return }
        let access = attachmentAccess
        Task { [weak self] in
            do {
                let data = try await access.openViewOnce(messageID: messageID)
                self?.viewOnce = ViewOncePresentation(messageID: messageID, imageData: data)
            } catch {
                self?.attachmentNotice = ConversationPresenter.unavailableText
            }
        }
    }

    /// The viewer closed: its in-memory photo is dropped. The file was already deleted and the row consumed at open.
    func closeViewOnce() {
        viewOnce = nil
    }

    /// Asks the messaging layer to download the conversation's pending files (once per `start()`).
    internal func fetchPendingAttachments() {
        let messaging = messaging
        let conversationID = conversationID
        guard !attachmentActivity.isFetchingPendingDownloads else { return }
        attachmentActivity.isFetchingPendingDownloads = true
        Task { [weak self] in
            await messaging.fetchPendingAttachments(conversationID: conversationID)
            self?.attachmentActivity.isFetchingPendingDownloads = false
        }
    }
}

public extension ConversationPresenter {
    /// Recording could not start (no microphone, or permission refused).
    static let microphoneUnavailableText = "Microphone unavailable"
}
