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

    /// `<age> · <i> of <n>` (the artboard's "2 h ago · 2 of 3").
    public static func subtitle(timestamp: Int64, now: Int64, index: Int, count: Int) -> String {
        "\(StoriesPresenter.age(timestamp: timestamp, now: now)) · \(index + 1) of \(count)"
    }

    /// The header's play-state button: Pause while progress runs, Play once paused.
    public static func pauseLabel(isPaused: Bool) -> String {
        isPaused ? "Play" : "Pause"
    }

    /// A pointer whose content type starts `video/` is a video; any other pointer a photo; no pointer a text story.
    public static func kind(of item: StoryViewerItem) -> Kind {
        guard let pointer = item.attachmentJSON else { return .text }
        return contentType(pointer)?.lowercased().hasPrefix("video/") == true ? .video : .photo
    }

    /// The stage's VoiceOver label: the story's text, or Photo / Video plus the caption.
    public static func stageLabel(_ item: StoryViewerItem) -> String {
        stageLabel(item, kind: kind(of: item))
    }

    /// The same label for an item whose kind is already known (the model remembers it per story).
    static func stageLabel(_ item: StoryViewerItem, kind: Kind) -> String {
        let base: String
        switch kind {
        case .text:
            return item.body ?? ""
        case .photo:
            base = "Photo"
        case .video:
            base = "Video"
        }
        guard let caption = item.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty else {
            return base
        }
        return "\(base), \(caption)"
    }

    /// The link chip's URL: only an https link with a host (`StoryRules.isSecureLink`), never anything else.
    public static func link(_ item: StoryViewerItem) -> URL? {
        guard let raw = item.linkURL, StoryRules.isSecureLink(raw) else { return nil }
        return URL(string: raw)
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
