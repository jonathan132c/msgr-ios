import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol

/// Link previews over the live pipeline (MSGR-5.13-IOS).
///
/// Invariants:
/// - "Generate link previews" is read from the stored preferences on every call (`preferences`, the shell's
///   `PrivacyPreferencesCache.current()`, whose unreadable fallback is OFF): while it is off nothing is fetched
///   (`.disabled` before `linkMetadata` is touched) and a card handed to `sendText` is dropped.
/// - The fetch is `linkMetadata` (MsgrProtocol's `LinkPreviewFetcher` in the app): its own ephemeral session, never
///   the relay's client. Any failure is `.unavailable`; cancelling the calling task (Remove) cancels the fetch.
/// - Nothing here logs a URL, a title or a body.
extension LiveConversationMessaging {
    func linkPreviewsEnabled() async -> Bool {
        preferences().linkPreviews
    }

    func generateLinkPreview(conversationID _: String, url: URL) async throws -> LinkPreviewDraft {
        guard preferences().linkPreviews else { throw LinkPreviewRefusal.disabled }
        guard LinkPreviewRules.isFetchable(url) else { throw LinkPreviewRefusal.unavailable }
        do throws(LinkPreviewFetchFailure) {
            let metadata = try await linkMetadata.fetch(url)
            return LinkPreviewDraft(
                url: url,
                title: metadata.title,
                description: metadata.description,
                image: metadata.image
            )
        } catch .cancelled {
            throw CancellationError()
        } catch {
            throw LinkPreviewRefusal.unavailable
        }
    }

    /// The protocol layer's card for a screen draft, or nil (none, or the preference was turned off since).
    func outgoingLinkPreview(_ draft: LinkPreviewDraft?) -> OutgoingLinkPreview? {
        guard let draft, preferences().linkPreviews else { return nil }
        return OutgoingLinkPreview(
            url: draft.url.absoluteString,
            title: draft.title,
            description: draft.description,
            image: draft.image
        )
    }
}
