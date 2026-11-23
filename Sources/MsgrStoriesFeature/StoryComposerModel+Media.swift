import Foundation
import MsgrCore

/// MSGR-23.9-IOS: the Photo and Video tabs. Media arrives as plain data (`StoryMedia`) from the view's PhotosPicker (or
/// a DEBUG UI-test fixture); the 30 s video rule is decided HERE, in the feature layer, before anything reaches the
/// shell, and the caption cap mirrors the text cap. Metadata stripping is not a UI step — the shell's send path
/// (MsgrProtocol) does it, so no picker path can skip it.
public extension StoryComposerModel {
    /// A video preview is always muted; the view binds its player to this, so it is a value a test can read.
    var isPreviewMuted: Bool {
        true
    }

    /// Selects a header segment. Media of another kind is released (a photo never posts from the Video tab); the
    /// typed text, font, background and link are kept for the Text tab.
    func selectTab(_ selected: StoryComposerTab) {
        guard !isPosting, selected != tab else { return }
        tab = selected
        if let picked = pickedMedia, Self.tab(for: picked.kind) != selected {
            releaseMedia()
        }
        mediaError = nil
    }

    /// Opens the picker for the current Photo / Video tab (a DEBUG UI-test launch picks its fixture media instead).
    func beginPicking() {
        guard tab != .text, !isPosting else { return }
        #if DEBUG
            if let source = uiTestMediaSource, let media = source(tab) {
                pick(media)
                return
            }
        #endif
        isPickingMedia = true
    }

    /// Takes `media` as the story's photo or video and returns whether it was taken. A video without a length or longer
    /// than `StoryRules.maxVideoMilliseconds` is refused with "Videos can be up to 30 seconds", its file deleted, and
    /// nothing stays picked; exactly 30 s is accepted. Picking switches to the media's own tab.
    ///
    /// While a post is in flight, or once the composer has closed (a picker load that finished late), the pick is
    /// refused and its file deleted, so no plaintext copy is left behind.
    @discardableResult
    func pick(_ media: StoryMedia) -> Bool {
        guard !isPosting, !isClosed else {
            if media != pickedMedia {
                releaseMedia(deleting: media)
            }
            return false
        }
        isLoadingMedia = false
        if media.kind == .video {
            guard let length = media.durationMilliseconds, StoryRules.isAcceptedVideo(milliseconds: length) else {
                releaseMedia(deleting: media)
                refuseVideo()
                return false
            }
        }
        if let previous = pickedMedia, previous != media {
            releaseMedia(deleting: previous)
        }
        pickedMedia = media
        tab = Self.tab(for: media.kind)
        mediaError = nil
        return true
    }

    /// A picked item started loading: the canvas shows progress until `pick`, `refuseVideo` or `mediaLoadFailed`.
    func beginLoadingMedia() {
        guard !isClosed else { return }
        isLoadingMedia = true
    }

    /// A video refused for its length — by `pick`, or by the picker before it copied anything: "Videos can be up to
    /// 30 seconds", nothing picked.
    func refuseVideo() {
        isLoadingMedia = false
        guard !isPosting, !isClosed else { return }
        tab = .video
        releaseMedia()
        mediaError = StoryComposerPresenter.videoTooLong
    }

    /// The picker could not hand the item over (iCloud media unavailable, a failed transfer): says so and keeps
    /// whatever was picked before.
    func mediaLoadFailed() {
        isLoadingMedia = false
        guard !isClosed else { return }
        mediaError = StoryComposerPresenter.mediaUnavailable
    }

    /// The picked photo `media` cannot be drawn (the bounded decoder refused it, e.g. a panorama over 8192 px): it is
    /// dropped so Post cannot send a photo the author never saw, and "Couldn't show that photo" says why.
    func photoUndecodable(_ media: StoryMedia) {
        guard media == pickedMedia, !isPosting else { return }
        releaseMedia()
        mediaError = StoryComposerPresenter.photoUndecodable
    }

    /// The picked photo `media` was decoded and drawn on the canvas: only now can it be posted (MSGR-11.178-IOS), so
    /// Post is never tappable while the canvas is still empty. A report for a photo since replaced by other bytes
    /// changes nothing; the canvas decodes per byte content (`.task(id: data)`), so a re-pick of the same bytes counts.
    func photoDecoded(_ media: StoryMedia) {
        guard let picked = pickedMedia, picked.content == media.content else { return }
        decodedPhoto = picked
    }

    /// The typed caption, cut to `StoryRules.maxCaptionLength` characters; returns what was kept.
    @discardableResult
    func updateCaption(_ new: String) -> String {
        caption = String(new.prefix(StoryRules.maxCaptionLength))
        return caption
    }

    /// A picked video's length in whole milliseconds (rounded); nil when it is not a finite, non-negative, plausible
    /// length — which `pick` then refuses.
    nonisolated static func milliseconds(seconds: Double) -> Int64? {
        guard seconds.isFinite, seconds >= 0, seconds < 1e12 else { return nil }
        return Int64((seconds * 1000).rounded())
    }

    /// The tab a picked kind belongs on.
    nonisolated static func tab(for kind: StoryMedia.Kind) -> StoryComposerTab {
        kind == .photo ? .photo : .video
    }

    /// A photo held as bytes is drawn by the canvas's bounded decoder, so Post waits for `photoDecoded`.
    nonisolated static func awaitsDecode(_ media: StoryMedia) -> Bool {
        guard media.kind == .photo, case .data = media.content else { return false }
        return true
    }
}

extension StoryComposerModel {
    /// The caption a post carries: trimmed, nil when blank.
    var postedCaption: String? {
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Drops the picked media and its caption; a video's temporary file is deleted so no plaintext copy outlives the
    /// compose.
    func releaseMedia() {
        if let pickedMedia {
            releaseMedia(deleting: pickedMedia)
        }
        pickedMedia = nil
        decodedPhoto = nil
        caption = ""
    }

    func releaseMedia(deleting media: StoryMedia) {
        if case let .file(url) = media.content {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
