import Foundation
import MsgrCore

/// The composer's link-preview card (MSGR-5.13-IOS).
///
/// Invariants:
/// - Nothing is fetched until the user taps Generate preview (`generateLinkPreview`), and Generate preview is offered
///   (`linkPreviewOfferURL`) only for the draft's FIRST https link, only while "Generate link previews" is on
///   (`linkPreviewsEnabled`, read through the messaging seam on every `start()`; unreadable reads as off), only while
///   composing a loaded direct chat (not a group, edit, request or blocked chat). The messaging layer also
///   enforces the preference and destination policy.
/// - Remove (`removeLinkPreview`) cancels a running fetch and keeps that link from being offered again in this draft
///   — an explicit stop, never reported as a failure. A link that leaves the draft (or stops being its first https
///   link) drops its card and cancels its fetch. `stop()` cancels it as well.
/// - Send is never blocked: only a `.loaded` card whose url is still one of the body's links goes with the text
///   (`takeLinkPreview`); while loading, after a failure or a removal the text is sent alone.
public extension ConversationModel {
    /// The link Generate preview would fetch now, or nil when it is not offered.
    var linkPreviewOfferURL: URL? {
        guard snapshot != nil, !isGroup, linkPreviewsEnabled, composerMode == .compose, editingMessageID == nil,
              let url = LinkPreviewRules.firstHTTPSURL(in: draft)
        else { return nil }
        switch linkPreview {
        case .idle, .failed: return url
        case .loading, .loaded, .removed: return nil
        }
    }

    /// The card the composer shows above the field, or nil.
    var linkPreviewCard: LinkPreviewDraft? {
        guard case let .loaded(card) = linkPreview else { return nil }
        return card
    }

    /// Generate preview: fetches the offered link's card through the messaging seam. A failure leaves `.failed` (the
    /// text still sends); a cancelled fetch changes nothing.
    func generateLinkPreview() {
        guard let url = linkPreviewOfferURL else { return }
        cancelLinkPreviewFetch()
        linkPreview = .loading(url: url)
        let messaging = messaging
        let conversationID = conversationID
        linkPreviewFetch = Task { [weak self] in
            let outcome: LinkPreviewComposerState
            do {
                let card = try await messaging.generateLinkPreview(conversationID: conversationID, url: url)
                outcome = .loaded(LinkPreviewDraft(
                    url: url,
                    title: card.title,
                    description: card.description,
                    image: card.image
                ))
            } catch {
                outcome = .failed(url: url)
            }
            guard !Task.isCancelled, let self, linkPreview == .loading(url: url) else { return }
            linkPreview = outcome
            linkPreviewFetch = nil
        }
    }

    /// Remove (the card's or the loading bar's close button): cancels a running fetch; the link is not offered again
    /// until it leaves the draft.
    func removeLinkPreview() {
        guard let url = linkPreview.url else { return }
        cancelLinkPreviewFetch()
        linkPreview = .removed(url: url)
    }
}

extension ConversationModel {
    /// Reads "Generate link previews" through the seam (an unreadable store answers false).
    func refreshLinkPreviewsEnabled() {
        let messaging = messaging
        Task { [weak self] in
            let isOn = await messaging.linkPreviewsEnabled()
            self?.linkPreviewsEnabled = isOn
        }
    }

    func cancelLinkPreviewFetch() {
        linkPreviewFetch?.cancel()
        linkPreviewFetch = nil
        if case .loading = linkPreview {
            linkPreview = .idle
        }
    }

    /// The draft changed: a card (or fetch, or removal) for a link that is no longer the draft's first https link is
    /// dropped.
    func linkPreviewDraftChanged() {
        guard let url = linkPreview.url, LinkPreviewRules.firstHTTPSURL(in: draft) != url else { return }
        cancelLinkPreviewFetch()
        linkPreview = .idle
    }

    /// The card that goes with `body`, if any, and resets the composer's card for the next draft.
    func takeLinkPreview(for body: String) -> LinkPreviewDraft? {
        defer {
            cancelLinkPreviewFetch()
            linkPreview = .idle
        }
        guard case let .loaded(card) = linkPreview,
              LinkPreviewRules.previewURLMatchesBody(url: card.url.absoluteString, body: body)
        else { return nil }
        return card
    }
}
