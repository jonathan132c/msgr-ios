import Foundation
import MsgrCore

/// A generated link-preview card for the composer's draft (MSGR-5.13-IOS), as the messaging layer hands it to the
/// screen and the screen hands it back to send: the https `url` (the draft's first one), sanitized plain-text `title`
/// and `description`, and the fetched raster thumbnail's bytes, in memory only (the send path strips, seals and uploads
/// them). Feature-owned, so the screen never sees a protocol type; nothing here is logged.
public struct LinkPreviewDraft: Equatable, Sendable {
    public let url: URL
    public let title: String?
    public let description: String?
    public let image: Data?

    public init(url: URL, title: String?, description: String?, image: Data?) {
        self.url = url
        self.title = LinkPreviewRules.boundedTitle(title)
        self.description = LinkPreviewRules.boundedDescription(description)
        self.image = image
    }

    /// The hostname the card shows ("news.example").
    public var hostname: String {
        LinkPreviewRules.displayHost(url.absoluteString) ?? url.absoluteString
    }
}

/// Why no card was generated, as the screen shows it. Feature-owned so the screen never sees a fetch error; every case
/// leaves the text sendable.
public enum LinkPreviewRefusal: Error, Equatable, Sendable {
    /// "Generate link previews" is off (or unreadable): nothing was fetched.
    case disabled
    /// The site gave nothing usable in time (timeout, redirects, a refused address, no metadata, offline).
    case unavailable
}

/// Where the composer's preview card is (MSGR-5.13-IOS). Sending is never blocked by any state: only a `.loaded` card
/// whose url is still the draft's first https link goes with the text.
public enum LinkPreviewComposerState: Equatable, Sendable {
    /// No card: nothing generated for the current link (the only state the automatic fetch starts from).
    case idle
    /// The debounce elapsed (MSGR-5.20-IOS); the fetch for `url` is running.
    case loading(url: URL)
    /// The card for `draft.url`, shown above the field.
    case loaded(LinkPreviewDraft)
    /// The fetch for `url` failed; the text sends as is, and it is not retried until the link changes.
    case failed(url: URL)
    /// The user removed the card for `url`; it is not generated again while that link stays first in the draft.
    case removed(url: URL)

    /// The link the state is about, or nil when idle.
    public var url: URL? {
        switch self {
        case .idle: nil
        case let .loading(url), let .failed(url), let .removed(url): url
        case let .loaded(draft): draft.url
        }
    }
}
