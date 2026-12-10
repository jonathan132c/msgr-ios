import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import XCTest

/// MSGR-5.5-IOS: the pure attachment strings — view-once (unopened, opened, sent), the voice chip "0:42 · 1x" and its
/// cycle, file sizes, "Couldn't open attachment", the too-large and rate-limit lines.
final class ConversationPresenterAttachmentTests: XCTestCase {
    private let presenter = ConversationPresenter(
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US_POSIX"),
        tintCount: 5
    )

    private func descriptor(
        _ contentType: String,
        state: AttachmentState = .stored,
        viewOnce: Bool = false,
        durationMs: Int64? = nil,
        fileName: String? = nil,
        size: Int64 = 1_234_567,
        waveform: [UInt8]? = nil
    ) -> AttachmentDescriptor {
        AttachmentDescriptor(
            position: 0,
            contentType: contentType,
            fileName: fileName,
            size: size,
            durationMs: durationMs,
            width: nil,
            height: nil,
            viewOnce: viewOnce,
            state: state,
            waveform: waveform
        )
    }

    func testViewOnceReadsUnopenedOpenedAndSent() {
        let stored = presenter.attachment(descriptor("image/jpeg", viewOnce: true), outgoing: false)
        XCTAssertEqual(stored.label, "View-once photo")
        XCTAssertEqual(stored.kind, .viewOnce(openable: true))

        let pending = presenter.attachment(descriptor("image/jpeg", state: .pending, viewOnce: true), outgoing: false)
        XCTAssertEqual(pending.kind, .viewOnce(openable: false), "a photo still downloading cannot open")

        let opened = presenter.attachment(descriptor("image/jpeg", state: .consumed, viewOnce: true), outgoing: false)
        XCTAssertEqual(opened.label, "View-once photo · opened")
        XCTAssertEqual(opened.kind, .viewOnce(openable: false))

        let sent = presenter.attachment(descriptor("image/jpeg", state: .consumed, viewOnce: true), outgoing: true)
        XCTAssertEqual(sent.label, "View-once photo · sent")
        XCTAssertEqual(sent.kind, .viewOnce(openable: false))
        XCTAssertTrue(sent.isViewOnce)
    }

    func testTheVoiceChipReadsDurationAndSpeed() {
        XCTAssertEqual(ConversationPresenter.voiceChip(durationMs: 42000, speed: .normal), "0:42 · 1x")
        XCTAssertEqual(ConversationPresenter.voiceChip(durationMs: 42000, speed: .oneAndAHalf), "0:42 · 1.5x")
        XCTAssertEqual(ConversationPresenter.voiceChip(durationMs: 42000, speed: .double), "0:42 · 2x")
        let voice = presenter.attachment(
            descriptor("audio/mp4", durationMs: 42000, waveform: Array(repeating: 1, count: 24)),
            outgoing: false
        )
        XCTAssertEqual(voice.kind, .voice(durationMs: 42000, waveform: Array(repeating: 1, count: 24)))
        XCTAssertEqual(voice.label, "Voice message, 0:42")
    }

    /// The recording strip: "slide up to lock" only while the button is held, "Recording" once locked, and
    /// "Sending…" once the microphone stopped and the recording is being sent (never the slide hint).
    func testTheRecordingStripReadsEachRecorderState() {
        XCTAssertEqual(ConversationPresenter.recordingStripText(for: .recording), "Recording · slide up to lock")
        XCTAssertEqual(ConversationPresenter.recordingStripText(for: .locked), "Recording")
        let sending = ConversationPresenter.recordingStripText(for: .sending)
        XCTAssertEqual(sending, "Sending…")
        XCTAssertFalse(sending.contains("slide up to lock"), "a voice message being sent still offers the slide")
        XCTAssertFalse(ConversationPresenter.recordingStripShowsLiveDot(for: .sending), "the mic stopped")
        XCTAssertTrue(ConversationPresenter.recordingStripShowsLiveDot(for: .recording))
        XCTAssertTrue(ConversationPresenter.recordingStripShowsLiveDot(for: .locked))
    }

    /// The waveform is ONE VoiceOver element ("Waveform", "24 bars"), not one stop per bar.
    func testTheWaveformIsOneAccessibilityElementWithItsBarCount() {
        XCTAssertEqual(VoiceWaveform.accessibilityValue(VoiceWaveform.levels(nil)), "24 bars")
        XCTAssertEqual(VoiceWaveform.accessibilityLabel, "Waveform")
    }

    func testAFileShowsItsNameAndSize() {
        let file = presenter.attachment(descriptor("application/pdf", fileName: "contract.pdf"), outgoing: true)
        XCTAssertEqual(file.kind, .file(name: "contract.pdf", size: presenter.fileSize(1_234_567)))
        XCTAssertTrue(presenter.fileSize(1_234_567).contains("1.2"), presenter.fileSize(1_234_567))
        XCTAssertEqual(presenter.attachment(descriptor("application/zip"), outgoing: false).label.prefix(4), "File")
    }

    func testOnlySupportedVideoMediaUsesInlinePlayback() {
        let size = presenter.fileSize(1_234_567)
        let oldFile = descriptor("video/x-msvideo", durationMs: 3000, fileName: "archive.avi")
        XCTAssertEqual(presenter.attachment(oldFile, outgoing: false).kind, .file(name: "archive.avi", size: size))
        let namedMovie = descriptor("video/mp4", durationMs: 3000, fileName: "original.mp4")
        XCTAssertEqual(presenter.attachment(namedMovie, outgoing: false).kind, .file(name: "original.mp4", size: size))
        let pickedVideo = descriptor("video/quicktime", durationMs: 3000)
        XCTAssertEqual(
            presenter.attachment(pickedVideo, outgoing: false, expiresAt: 10000).kind,
            .video(durationMs: 3000, expiresAt: 10000)
        )
    }

    func testFailedAndPendingFiles() {
        let failed = presenter.attachment(descriptor("image/jpeg", state: .failed), outgoing: false)
        XCTAssertEqual(failed.label, "Couldn't open attachment")
        XCTAssertEqual(failed.kind, .unavailable)
        let failedViewOnce = presenter.attachment(
            descriptor("image/jpeg", state: .failed, viewOnce: true),
            outgoing: false
        )
        XCTAssertEqual(failedViewOnce.kind, .unavailable)
        let pending = presenter.attachment(descriptor("image/png", state: .pending), outgoing: false)
        XCTAssertEqual(pending.kind, .downloading)
        XCTAssertEqual(pending.label, "Photo")
    }

    /// MSGR-5.15-IOS AC2: a stored image/gif is drawn by the animated GIF component — never the static photo
    /// thumbnail, never the generic file row.
    func testAStoredGIFIsTheAnimatedKindNotAPhotoOrAFile() {
        let size = presenter.fileSize(1_234_567)
        let gif = presenter.attachment(descriptor("image/gif", fileName: "party.gif"), outgoing: false)
        XCTAssertNotEqual(gif.kind, .photo, "an image/gif was drawn as a static photo")
        XCTAssertNotEqual(gif.kind, .file(name: "party.gif", size: size))
        XCTAssertEqual(gif.kind, .gif(name: "party.gif", size: size))
        XCTAssertEqual(gif.label, "GIF")
        let upper = presenter.attachment(descriptor("IMAGE/GIF"), outgoing: true)
        XCTAssertEqual(upper.kind, .gif(name: "File", size: size), "the type match is case-insensitive")
        // Every other image is still the static photo.
        XCTAssertEqual(presenter.attachment(descriptor("image/jpeg"), outgoing: false).kind, .photo)
    }

    /// The GIF's non-stored states keep their existing presentations: still downloading reads "GIF", a failed
    /// download is "Couldn't open attachment" (NOT the decode fallback), a view-once GIF is a view-once bubble.
    func testAGIFThatIsNotStoredKeepsTheExistingStates() {
        let pending = presenter.attachment(descriptor("image/gif", state: .pending), outgoing: false)
        XCTAssertEqual(pending.kind, .downloading)
        XCTAssertEqual(pending.label, "GIF")
        let failed = presenter.attachment(descriptor("image/gif", state: .failed), outgoing: false)
        XCTAssertEqual(failed.kind, .unavailable)
        XCTAssertEqual(failed.label, "Couldn't open attachment")
        XCTAssertNil(ConversationPresenter.gifFallback(failed), "a failed download has no decode fallback")
        let viewOnce = presenter.attachment(descriptor("image/gif", viewOnce: true), outgoing: false)
        XCTAssertEqual(viewOnce.kind, .viewOnce(openable: true))
    }

    /// AC3's fallback row: the GIF's own name and size as the generic file row.
    func testAGIFFallsBackToTheGenericFileRow() throws {
        let size = presenter.fileSize(1_234_567)
        let gif = presenter.attachment(descriptor("image/gif", fileName: "party.gif"), outgoing: false)
        let fallback = try XCTUnwrap(ConversationPresenter.gifFallback(gif))
        XCTAssertEqual(fallback.kind, .file(name: "party.gif", size: size))
        XCTAssertEqual(fallback.label, "party.gif, \(size)")
        XCTAssertEqual(fallback.position, gif.position)
        XCTAssertNil(ConversationPresenter.gifFallback(presenter.attachment(descriptor("image/png"), outgoing: false)))
    }

    func testRefusalLines() {
        XCTAssertEqual(ConversationPresenter.tooLargeText, "This file is too large")
        XCTAssertEqual(
            ConversationPresenter.rateLimitedText(retryAfter: 60),
            "Too many attachments. Try again in 60 s."
        )
        XCTAssertEqual(ConversationPresenter.rateLimitedText(retryAfter: nil), "Too many attachments. Try again later.")
    }

    func testAnAttachmentRowCarriesItsFilesAndAnEmptyCaptionIsNotQuotable() {
        let message = ConversationMessage(
            id: "m",
            direction: .incoming,
            kind: .text,
            systemType: nil,
            timestamp: 0,
            body: nil,
            status: nil,
            quote: nil,
            attachments: [descriptor("image/jpeg")]
        )
        let row = presenter.row(for: message, peerName: "Mara")
        XCTAssertEqual(row.text, "")
        XCTAssertEqual(row.attachments.map(\.label), ["Photo"])
        XCTAssertFalse(row.isQuotable)
        XCTAssertTrue(row.accessibilityLabel.hasPrefix("Photo, "), row.accessibilityLabel)
    }
}
