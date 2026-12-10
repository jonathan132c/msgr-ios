import Foundation
import MsgrCore
import MsgrStorage

/// The story viewer's copy and accessibility text (MSGR-23.12-IOS, design/msgr/StoryViewer.dc.html). Pure functions.
public enum StoryViewerPresenter {
    /// What a story shows on the stage.
    public enum Kind: Equatable, Sendable {
        case text
        case photo
        case video
    }

    /// Shown in place of a photo or video whose download or digest / decrypt failed.
    public static let loadFailed = "Couldn't load this story"
    static let loadingVideo = "Loading video…"
    public static let goToChat = "Go to chat"
    public static let moreOptions = "More options"
    public static let close = "Close"
    public static let previousStory = "Previous story"
    public static let nextStory = "Next story"
    public static let openLink = "Open"
    public static let cancel = "Cancel"

    /// The reply field's placeholder (MSGR-23.6-IOS): "Reply to <first word of the author's name>…" (the artboard's
    /// "Reply to Mara…"), "Reply…" when no name is known.
    public static func replyPlaceholder(name: String?) -> String {
        guard let first = name?.split(whereSeparator: \.isWhitespace).first else { return "Reply…" }
        return "Reply to \(first)…"
    }

    /// A React button's label (MSGR-23.6-IOS): "React ❤️".
    public static func reactLabel(_ emoji: String) -> String {
        "React \(emoji)"
    }

    /// MSGR-23.24-IOS: what the header's tile is when it draws a picture / the initials — the chat row's wording. The
    /// tile is hidden from VoiceOver (the name and subtitle carry the header), so these are the shared tile's required
    /// labels and are never read out.
    public static func avatarPictureLabel(name: String) -> String {
        "\(name), profile picture"
    }

    public static func avatarPlaceholderLabel(name: String) -> String {
        "\(name), no profile picture"
    }

    /// `<age> · <i> of <n>` (the artboard's "2 h ago · 2 of 3").
    public static func subtitle(timestamp: Int64, now: Int64, index: Int, count: Int) -> String {
        "\(StoriesPresenter.age(timestamp: timestamp, now: now)) · \(index + 1) of \(count)"
    }

    /// The header's play-state button: Pause while progress runs, Play once paused.
    public static func pauseLabel(isPaused: Bool) -> String {
        isPaused ? "Play" : "Pause"
    }

    /// Own photos use local storage. Received media is classified by its attachment type.
    public static func kind(of item: StoryViewerItem) -> Kind {
        if item.ownKind == .photo {
            return .photo
        }
        if item.ownKind == .video {
            return .video
        }
        guard let pointer = item.attachmentJSON else { return .text }
        return contentType(pointer)?.lowercased().hasPrefix("video/") == true ? .video : .photo
    }

    /// The stage's VoiceOver label: the story's text, or Photo / Video plus the caption.
    public static func stageLabel(_ item: StoryViewerItem) -> String {
        stageLabel(item, kind: kind(of: item))
    }

    /// The same label for an item whose kind is already known (the model remembers it per story). The stage is one
    /// accessibility element that ignores its children, so a photo or video whose file failed (download or digest /
    /// decrypt alike) carries `loadFailed` in the label itself, or VoiceOver never reads it (MSGR-11.173-IOS).
    static func stageLabel(_ item: StoryViewerItem, kind: Kind, media: StoryViewerModel.Media = .none) -> String {
        var parts: [String]
        switch kind {
        case .text:
            return item.body ?? ""
        case .photo:
            parts = ["Photo"]
        case .video:
            parts = ["Video"]
        }
        if case .failed = media {
            parts.append(loadFailed)
        }
        if let caption = item.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
            parts.append(caption)
        }
        return parts.joined(separator: ", ")
    }

    /// The link chip's URL: only an https link with a host (`StoryRules.isSecureLink`), never anything else.
    public static func link(_ item: StoryViewerItem) -> URL? {
        guard let raw = item.linkURL, StoryRules.isSecureLink(raw) else { return nil }
        return URL(string: raw)
    }

    /// Whether `url` may leave the app: the same https-with-a-host rule as `link(_:)`, re-checked at open time.
    public static func isOpenable(_ url: URL) -> Bool {
        StoryRules.isSecureLink(url.absoluteString)
    }

    /// The confirmation before a link leaves the app: "Open <host>?".
    public static func openPrompt(for url: URL) -> String {
        "Open \(url.host() ?? url.absoluteString)?"
    }

    private static func contentType(_ pointer: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(pointer.utf8)) as? [String: Any] else {
            return nil
        }
        return object["contentType"] as? String
    }
}

/// A story's identity, under which `StoryViewerModel.kind(of:)` remembers the kind it parsed.
struct StoryKindKey: Hashable {
    let authorAci: String
    let timestamp: Int64
}
