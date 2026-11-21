import Foundation
import MsgrCore
import MsgrStorage
import Observation

/// The text-story composer (design/msgr/StoryCompose.dc.html, MSGR-23.14-IOS): what is typed, the font, background
/// and optional link, the Send to selection (My story, one group, MSGR-23.15-IOS, or one custom list, MSGR-23.16-IOS),
/// and the post / discard flow. It posts ONLY through `StoryComposeSeams.post` and lists groups and custom lists ONLY
/// through `StoryComposeSeams.groups` / `lists`.
///
/// Invariants: the text never holds more than `StoryRules.maxBodyLength` characters; Post is possible only while the
/// text is not blank and no post is in flight; a failed post keeps text, font, background and link and shows
/// "Couldn't post. Check your connection."; only a successful post or Discard close the composer, and Cancel with
/// content asks first ("Discard this story?").
@MainActor
@Observable
public final class StoryComposerModel: Identifiable {
    /// The font cycle Font style steps through, starting at display (`StoryRules.fonts`).
    nonisolated static let fontCycle = ["display", "body", "mono"]
    /// Moss, the artboard's default background.
    nonisolated static let defaultBackground = "#3E6B14"

    public nonisolated let id = UUID()
    public private(set) var text = ""
    public private(set) var font = fontCycle[0]
    public private(set) var background = defaultBackground
    public private(set) var link: String?
    /// "Use an https link" after a refused link, until the next accepted one.
    public private(set) var linkError: String?
    public private(set) var isPosting = false
    public private(set) var postFailed = false
    /// The Discard this story? question is up.
    public var isConfirmingDiscard = false
    /// The Add link entry is up.
    public var isEnteringLink = false
    /// The Send to card's radio selection (MSGR-23.15-IOS): My story until a group row is chosen.
    public internal(set) var audience: StoryAudience = .myStory
    /// The groups the Send to card lists, one row each (MSGR-23.15-IOS); empty until `loadGroups` answers.
    public private(set) var groups: [StoryGroupAudience] = []
    /// The custom lists the Send to card lists, one row each (MSGR-23.16-IOS); empty until `loadLists` answers.
    public internal(set) var lists: [StoryListAudience] = []
    /// The New custom list editor while it is up (MSGR-23.16-IOS, StoryComposerModel+Lists.swift).
    public var listEditor: StoryListEditorModel?
    @ObservationIgnored let seams: StoryComposeSeams
    @ObservationIgnored private let onClose: @MainActor () -> Void

    public init(seams: StoryComposeSeams, onClose: @escaping @MainActor () -> Void = {}) {
        self.seams = seams
        self.onClose = onClose
    }

    public var canPost: Bool {
        !isPosting && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The typed text, cut to `StoryRules.maxBodyLength` characters; returns what was kept.
    @discardableResult
    public func updateText(_ new: String) -> String {
        text = String(new.prefix(StoryRules.maxBodyLength))
        return text
    }

    /// display → body → mono → display.
    public func cycleFont() {
        let index = Self.fontCycle.firstIndex(of: font) ?? 0
        font = Self.fontCycle[(index + 1) % Self.fontCycle.count]
    }

    /// Selects one of the six backgrounds; anything else is ignored.
    public func selectBackground(_ id: String) {
        guard StoryRules.backgrounds.contains(id) else { return }
        background = id
    }

    /// Takes `raw` as the story's link when it is an https URL with a host; otherwise keeps the current link and says
    /// "Use an https link". Returns whether it was taken.
    @discardableResult
    public func submitLink(_ raw: String) -> Bool {
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard StoryRules.isSecureLink(candidate) else {
            linkError = StoryComposerPresenter.linkInsecure
            return false
        }
        link = candidate
        linkError = nil
        return true
    }

    /// Reads the groups a story can go to through `StoryComposeSeams.groups`; an unreadable store lists none (My story
    /// stays available). A selected group that is no longer listed falls back to My story.
    public func loadGroups() async {
        let loaded = await (try? seams.groups()) ?? []
        groups = loaded
        if case let .group(id) = audience, !loaded.contains(where: { $0.id == id }) {
            audience = .myStory
        }
    }

    /// Selects a Send to row: My story, or one of the listed groups or custom lists (anything else is ignored). Radio
    /// semantics: the selection is exactly one row.
    public func selectAudience(_ selected: StoryAudience) {
        switch selected {
        case .myStory:
            break
        case let .group(id):
            guard groups.contains(where: { $0.id == id }) else { return }
        case let .list(id):
            guard lists.contains(where: { $0.id == id }) else { return }
        }
        audience = selected
    }

    /// Posts the story to the selected audience; success closes the composer, failure keeps everything (the selection
    /// included) and shows the failure line.
    public func post() async {
        guard canPost else { return }
        isPosting = true
        postFailed = false
        let payload = StoryComposePayload(
            body: text, background: background, font: font, link: link, audience: audience
        )
        do {
            try await seams.post(payload)
            isPosting = false
            onClose()
        } catch {
            isPosting = false
            postFailed = true
        }
    }

    /// Cancel: closes at once when nothing was typed, else asks Discard this story?
    public func requestCancel() {
        guard !isPosting else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onClose()
        } else {
            isConfirmingDiscard = true
        }
    }

    /// Keep editing: back to the composer with everything intact.
    public func keepEditing() {
        isConfirmingDiscard = false
    }

    /// Discard: drops the story and closes.
    public func discard() {
        isConfirmingDiscard = false
        text = ""
        link = nil
        onClose()
    }
}
