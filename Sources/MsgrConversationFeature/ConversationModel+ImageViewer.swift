import Foundation
import MsgrStorage

/// The photo the full-screen image viewer shows (MSGR-5.9-IOS): which message, which of its files.
public struct ImageViewerPresentation: Equatable, Sendable {
    public let messageID: String
    public let position: Int
}

/// What the image viewer draws.
public enum ImageViewerContent: Equatable, Sendable {
    /// The photo is being decrypted from the local store.
    case loading
    /// The decrypted photo, held in memory only and dropped when the viewer closes.
    case loaded(Data)
    /// The decrypt threw while the file is still stored: "Couldn't load photo" and Try again.
    case failed
    /// The file is no longer stored (or never decodes): "Couldn't open attachment".
    case unavailable
}

/// The conversation screen's image viewer (MSGR-5.9-IOS): a tap on a photo thumbnail opens it full-screen inside the
/// app.
///
/// Invariants:
/// - Only a STORED photo that is NOT view-once opens, re-derived from the storage snapshot at every open — never
///   trusted from the view. A view-once photo (openable or consumed) has its own once-only viewer; this one never calls
///   `openViewOnce`, so it can neither consume one nor make a consumed one reopenable.
/// - The bytes come only from `ConversationAttachmentAccess.imageData` (the local encrypted store, the same pipeline
///   as the thumbnail), are held in memory only, and are dropped when the viewer closes — by Close, by the cover being
///   dismissed any other way (its `onDisappear`, e.g. the app lock replacing the tabs), by `stop()` and by any
///   snapshot that no longer holds the photo as stored (disappearing-message expiry, Delete for me).
/// - Nothing here reaches the network or logs.
public extension ConversationModel {
    /// A transient download failure remains pending with its transport key; failed integrity checks do not.
    func isRetryableMediaDownload(messageID: String, position: Int) -> Bool {
        guard let message = snapshot?.messages.first(where: { $0.id == messageID }),
              message.direction == .incoming,
              let file = message.attachments.first(where: { $0.position == position })
        else { return false }
        return (file.presentation == .image || file.presentation == .video) && !file.viewOnce && file.state == .pending
    }

    func retryMediaDownload(messageID: String, position: Int) async {
        guard isRetryableMediaDownload(messageID: messageID, position: position) else { return }
        await messaging.retryAttachment(conversationID: conversationID, messageID: messageID, position: position)
    }

    /// Opens `messageID`'s photo at `position` in the viewer and starts decrypting it. Ignored while a viewer is up and
    /// for anything that is not a stored, non-view-once photo.
    func openImage(messageID: String, position: Int) {
        guard imageViewer == nil, viewOnce == nil, isViewableImage(messageID: messageID, position: position) else {
            return
        }
        imageViewer = ImageViewerPresentation(messageID: messageID, position: position)
        loadImage()
    }

    /// The failed state's Try again: decrypts the same photo once more.
    func retryImage() {
        guard imageViewer != nil, imageViewerContent == .failed else { return }
        loadImage()
    }

    /// Closes the viewer and drops its decrypted bytes (an in-flight decrypt is cancelled and its result ignored).
    func closeImageViewer() {
        imageLoad?.cancel()
        imageLoad = nil
        imageViewer = nil
        imageViewerContent = .loading
    }

    /// The screen's `onDisappear`. On iOS a full-screen cover hides its presenter, so presenting the image viewer
    /// fires this too: while the viewer is up the screen has NOT gone away, so it keeps observing (expiry and Delete
    /// for me must still close the viewer) and keeps the viewer. A real teardown with the viewer up (the app lock
    /// replacing the tabs) dismisses the cover, whose own `onDisappear` closes the viewer and drops its bytes.
    func screenDisappeared() {
        isVisible = false
        guard imageViewer == nil else { return }
        stop()
    }
}

extension ConversationModel {
    /// Whether `messageID`'s file at `position` is a stored, non-view-once image in the latest snapshot.
    func isViewableImage(messageID: String, position: Int) -> Bool {
        guard let message = snapshot?.messages.first(where: { $0.id == messageID }),
              let file = message.attachments.first(where: { $0.position == position })
        else { return false }
        return file.presentation == .image && !file.viewOnce && file.state == .stored
    }

    /// Every snapshot: a photo that is no longer stored (expired, deleted, its row gone) closes the viewer.
    func reconcileImageViewer() {
        guard let shown = imageViewer, !isViewableImage(messageID: shown.messageID, position: shown.position) else {
            return
        }
        closeImageViewer()
    }

    /// Decrypts the shown photo through the local access seam; a throw is Try again while the file is still stored,
    /// unavailable otherwise.
    func loadImage() {
        guard let shown = imageViewer else { return }
        imageLoad?.cancel()
        imageViewerContent = .loading
        let access = attachmentAccess
        imageLoad = Task { [weak self] in
            let data = try? await access.imageData(messageID: shown.messageID, position: shown.position)
            guard let self, !Task.isCancelled, imageViewer == shown else { return }
            if let data {
                imageViewerContent = .loaded(data)
            } else {
                imageViewerContent = isViewableImage(messageID: shown.messageID, position: shown.position)
                    ? .failed
                    : .unavailable
            }
        }
    }
}
