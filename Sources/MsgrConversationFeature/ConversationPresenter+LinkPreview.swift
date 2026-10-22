import Foundation
import MsgrCore
import MsgrStorage

/// A link-preview card under a bubble's text (MSGR-5.13-IOS), formatted for display: the persisted url (what a tap
/// opens, re-checked by `MessageLinkOpening`), the hostname, the plain-text title and description, and the thumbnail's
/// attachment position once it is stored (nil: no image, still downloading, or failed — the card shows text only).
public struct LinkPreviewCardContent: Equatable, Sendable {
    public let url: URL
    public let hostname: String
    public let title: String?
    public let description: String?
    public let thumbnailPosition: Int?

    /// "Link preview: <title>, <hostname>" (the hostname alone without a title).
    public var label: String {
        ConversationPresenter.linkPreviewLabel(title: title, hostname: hostname)
    }

    public init(url: URL, hostname: String, title: String?, description: String?, thumbnailPosition: Int?) {
        self.url = url
        self.hostname = hostname
        self.title = title
        self.description = description
        self.thumbnailPosition = thumbnailPosition
    }
}

/// The link-preview strings and mapping (MSGR-5.13-IOS).
public extension ConversationPresenter {
    /// The composer's button that fetches a card for the draft's link.
    static let generateLinkPreviewTitle = "Generate preview"
    /// The card's and the loading bar's close button.
    static let removeLinkPreviewTitle = "Remove link preview"
    /// The composer bar while the card is fetched.
    static let linkPreviewLoadingText = "Loading preview…"
    /// The composer bar after a failed fetch: the text still sends.
    static let linkPreviewFailedText = "No preview available. Your message will send as text."
    /// The card's tap action name (VoiceOver).
    static let openLinkPreviewAction = "Open link"

    /// The card for a stored preview; nil when its url is not an http(s) URL with a host (never drawn, never opened).
    static func linkPreviewCard(_ preview: LinkPreviewDescriptor) -> LinkPreviewCardContent? {
        guard let url = URL(string: preview.url), WebLinks.isAllowed(url) else { return nil }
        let thumbnail = preview.thumbnail.flatMap { $0.state == .stored ? $0.position : nil }
        return LinkPreviewCardContent(
            url: url,
            hostname: LinkPreviewRules.displayHost(preview.url) ?? preview.url,
            title: LinkPreviewRules.boundedTitle(preview.title),
            description: LinkPreviewRules.boundedDescription(preview.description),
            thumbnailPosition: thumbnail
        )
    }

    /// "Link preview: <title>, <hostname>", or "Link preview: <hostname>".
    static func linkPreviewLabel(title: String?, hostname: String) -> String {
        guard let title else { return "Link preview: \(hostname)" }
        return "Link preview: \(title), \(hostname)"
    }

    /// The Generate preview button's accessibility label: "Generate preview for <hostname>".
    static func generateLinkPreviewLabel(for url: URL) -> String {
        "\(generateLinkPreviewTitle) for \(LinkPreviewRules.displayHost(url.absoluteString) ?? url.absoluteString)"
    }
}
