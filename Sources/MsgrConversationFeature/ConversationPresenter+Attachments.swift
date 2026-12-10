import Foundation
import MsgrCore
import MsgrStorage

/// One file of a message row, formatted for display (MSGR-5.5-IOS). Built only by `ConversationPresenter`.
public struct AttachmentRowContent: Equatable, Sendable {
    /// What the bubble draws for the file.
    public enum Kind: Equatable, Sendable {
        /// A stored photo: its decrypted thumbnail.
        case photo
        /// A stored `image/gif` (MSGR-5.15-IOS): played by `AnimatedGIFView`, looping. `name` and `size` are the
        /// generic file row it falls back to when its bytes do not decode as a GIF (`ConversationPresenter
        /// .gifFallback`).
        case gif(name: String, size: String)
        /// A view-once photo: the dashed 48 pt bubble; `openable` while an incoming one is stored and not yet opened.
        case viewOnce(openable: Bool)
        /// A voice message: play button, 24 bars, and the chip ("0:42 · 1x").
        case voice(durationMs: Int64, waveform: [UInt8]?)
        case video(durationMs: Int64?, expiresAt: Int64?)
        /// Any other file: its icon, name and size; opens in Quick Look.
        case file(name: String, size: String)
        /// An incoming file still downloading.
        case downloading
        /// The download did not verify: "Couldn't open attachment".
        case unavailable
    }

    /// The file's index in the message (what the access seam is asked for).
    public let position: Int
    public let kind: Kind
    /// What the bubble reads and VoiceOver says: "Photo", "View-once photo · opened", "Voice message, 0:42", the file's
    /// name and size, "Couldn't open attachment".
    public let label: String

    /// Whether this is a view-once photo (drawn as its own dashed bubble).
    public var isViewOnce: Bool {
        if case .viewOnce = kind {
            return true
        }
        return false
    }
}

public extension ConversationPresenter {
    /// A photo bubble's label.
    static let photoText = "Photo"
    /// An animated GIF's label (MSGR-5.15-IOS).
    static let gifText = "GIF"
    /// The content type drawn by the animated GIF component.
    static let gifContentType = "image/gif"
    /// An unopened view-once photo.
    static let viewOnceText = "View-once photo"
    /// The receiver's view-once photo after it was opened (and deleted).
    static let viewOnceOpenedText = "View-once photo · opened"
    /// The sender's view-once photo (the original is never kept).
    static let viewOnceSentText = "View-once photo · sent"
    /// A voice message's label prefix.
    static let voiceText = "Voice message"
    /// A file whose download did not verify (digest or tag), or that the server no longer has.
    static let unavailableText = "Couldn't open attachment"
    /// The early (and the send path's) refusal over the 100 MiB cap.
    static let tooLargeText = "This file is too large"

    /// A photo thumbnail's VoiceOver hint: a tap opens it full-screen (MSGR-5.9-IOS).
    static let openPhotoHint = "Opens the photo full screen"
    /// An animated GIF's VoiceOver hint: a tap plays it again from the start (MSGR-5.15-IOS). It never opens the
    /// photo viewer, which would show one still frame.
    static let replayGIFHint = "Plays the GIF again"

    /// The hint an animated GIF announces (MSGR-11.81-IOS): `replayGIFHint`, except under Reduce Motion, where only
    /// the first frame shows and a tap restarts nothing visible — there it is empty, so no replay is announced.
    static func gifHint(reduceMotion: Bool) -> String {
        reduceMotion ? "" : replayGIFHint
    }

    /// The image viewer (MSGR-5.9-IOS) while the photo decrypts (what VoiceOver reads for the spinner).
    static let imageLoadingText = "Loading photo"
    static let preparingPhotoText = "Preparing photo"
    static let sendingPhotoText = "Sending photo"
    static let videoText = "Video"
    static let sendVideoTitle = "Send video"
    static let preparingVideoText = "Preparing video"
    static let sendingVideoText = "Sending video"
    static let videoLoadFailedText = "Couldn't load video"
    static let playVideoTitle = "Play video"
    static let expandVideoTitle = "Full screen"
    /// The image viewer when the decrypt failed but the file is still stored; Try again re-reads it.
    static let imageLoadFailedText = "Couldn't load photo"
    /// The image viewer's retry button.
    static let retryTitle = "Try again"
    /// The full-screen viewers' close button.
    static let closeTitle = "Close"

    /// The image viewer's accessibility value: the zoom as a whole percentage ("Zoom 100%", "Zoom 250%"), plus
    /// ", moved" while the zoomed photo is panned away from its centre.
    static func imageZoomValue(scale: Double, moved: Bool) -> String {
        let percent = Int((scale * 100).rounded())
        return moved ? "Zoom \(percent)%, moved" : "Zoom \(percent)%"
    }

    /// The recording strip while the record button is held.
    static let recordingHoldText = "Recording · slide up to lock"
    /// The recording strip once the recording is locked (hands-free).
    static let recordingLockedText = "Recording"
    /// The recording strip once the microphone stopped and the voice message is being sealed and sent.
    static let sendingVoiceText = "Sending…"

    /// What the recording strip reads for `state`: the slide hint only while the button is held, "Recording" once
    /// locked, "Sending…" once the microphone stopped (the slide no longer does anything).
    static func recordingStripText(for state: RecordingState) -> String {
        switch state {
        case .idle, .recording: recordingHoldText
        case .locked: recordingLockedText
        case .sending: sendingVoiceText
        }
    }

    /// Whether the recording strip shows the live recording dot: not once the microphone stopped (`.sending`).
    static func recordingStripShowsLiveDot(for state: RecordingState) -> Bool {
        state != .sending
    }

    /// The voice chip: "<m:ss> · <speed>" ("0:42 · 1x").
    static func voiceChip(durationMs: Int64, speed: PlaybackSpeed) -> String {
        "\(VoiceDuration.text(milliseconds: durationMs)) · \(speed.label)"
    }

    /// The rate-limit line: "Too many attachments. Try again in 60 s." (without a delay: "… Try again later.").
    static func rateLimitedText(retryAfter: Int64?) -> String {
        guard let retryAfter, retryAfter > 0 else { return "Too many attachments. Try again later." }
        return "Too many attachments. Try again in \(retryAfter) s."
    }

    /// `size` bytes as the file row shows it ("1.2 MB"), in the presenter's locale.
    func fileSize(_ size: Int64) -> String {
        Measurement(value: Double(max(size, 0)), unit: UnitInformationStorage.bytes)
            .formatted(.byteCount(style: .file).locale(locale))
    }

    /// One file of a message, formatted.
    func attachment(
        _ descriptor: AttachmentDescriptor, outgoing: Bool, expiresAt: Int64? = nil
    ) -> AttachmentRowContent {
        let position = descriptor.position
        if descriptor.presentation == .image, descriptor.viewOnce {
            return viewOnce(descriptor, outgoing: outgoing)
        }
        switch descriptor.state {
        case .failed:
            return AttachmentRowContent(position: position, kind: .unavailable, label: Self.unavailableText)
        case .pending, .consumed:
            return AttachmentRowContent(position: position, kind: .downloading, label: summary(descriptor))
        case .stored:
            break
        }
        switch descriptor.presentation {
        case .image where Self.isGIF(descriptor):
            // MSGR-5.15-IOS: the animated component, carrying the generic file row it falls back to.
            return AttachmentRowContent(
                position: position,
                kind: .gif(name: Self.fileName(descriptor.fileName), size: fileSize(descriptor.size)),
                label: Self.gifText
            )
        case .image:
            return AttachmentRowContent(position: position, kind: .photo, label: Self.photoText)
        case .voice:
            let duration = descriptor.durationMs ?? 0
            return AttachmentRowContent(
                position: position,
                kind: .voice(durationMs: duration, waveform: descriptor.waveform),
                label: "\(Self.voiceText), \(VoiceDuration.text(milliseconds: duration))"
            )
        case .video where !descriptor.viewOnce:
            return AttachmentRowContent(
                position: position, kind: .video(durationMs: descriptor.durationMs, expiresAt: expiresAt),
                label: Self.videoText
            )
        case .file, .video:
            let name = Self.fileName(descriptor.fileName)
            let size = fileSize(descriptor.size)
            return AttachmentRowContent(
                position: position,
                kind: .file(name: name, size: size),
                label: "\(name), \(size)"
            )
        }
    }

    /// A view-once photo: "· sent" on the sender's side; on the receiver's, openable once stored, "· opened" once
    /// consumed, "Couldn't open attachment" when its download failed.
    private func viewOnce(_ descriptor: AttachmentDescriptor, outgoing: Bool) -> AttachmentRowContent {
        let position = descriptor.position
        if outgoing {
            return AttachmentRowContent(
                position: position,
                kind: .viewOnce(openable: false),
                label: Self.viewOnceSentText
            )
        }
        switch descriptor.state {
        case .consumed:
            return AttachmentRowContent(
                position: position,
                kind: .viewOnce(openable: false),
                label: Self.viewOnceOpenedText
            )
        case .failed:
            return AttachmentRowContent(position: position, kind: .unavailable, label: Self.unavailableText)
        case .stored, .pending:
            return AttachmentRowContent(
                position: position,
                kind: .viewOnce(openable: descriptor.state == .stored),
                label: Self.viewOnceText
            )
        }
    }

    /// Whether `descriptor` is an animated GIF by its declared type (decoding decides later whether it plays).
    static func isGIF(_ descriptor: AttachmentDescriptor) -> Bool {
        descriptor.contentType.lowercased() == gifContentType
    }

    /// The generic file row a `.gif` row degrades to when its bytes do not decode as a GIF (MSGR-5.15-IOS): the same
    /// icon / name / size row as any other file, never the animated component and never a crash. Nil for any other
    /// kind. Distinct from `.unavailable`, which is a download whose digest or tag did not verify.
    static func gifFallback(_ content: AttachmentRowContent) -> AttachmentRowContent? {
        guard case let .gif(name, size) = content.kind else { return nil }
        return AttachmentRowContent(
            position: content.position,
            kind: .file(name: name, size: size),
            label: "\(name), \(size)"
        )
    }

    /// "Photo", "GIF", "Voice message" or the file's name.
    private func summary(_ descriptor: AttachmentDescriptor) -> String {
        switch descriptor.presentation {
        case .image where Self.isGIF(descriptor): Self.gifText
        case .image: Self.photoText
        case .voice: Self.voiceText
        case .video: Self.videoText
        case .file: Self.fileName(descriptor.fileName)
        }
    }

    /// The file's name, or "File".
    static func fileName(_ name: String?) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "File" : trimmed
    }
}
