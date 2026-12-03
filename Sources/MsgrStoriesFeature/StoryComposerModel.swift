import Foundation
import MsgrCore
import MsgrStorage
import Observation

/// The story composer (design/msgr/StoryCompose.dc.html, MSGR-23.14-IOS): what is typed, the font, background and
/// optional link, the Send to selection (My story, one group, MSGR-23.15-IOS, or one custom list, MSGR-23.16-IOS), the
/// Photo / Video tabs' picked media and caption (MSGR-23.9-IOS, StoryComposerModel+Media.swift), and the post /
/// discard flow. It posts ONLY through `StoryComposeSeams.post` and lists groups and custom lists ONLY through
/// `StoryComposeSeams.groups` / `lists`.
///
/// Invariants: the text never holds more than `StoryRules.maxBodyLength` characters and a caption never more than
/// `StoryRules.maxCaptionLength`; Post is possible only while no post is in flight and — on the Text tab — the text is
/// not blank or — on Photo / Video — media is picked (a photo also decoded, MSGR-11.178-IOS); a failed post keeps
/// text, font, background, link and media and shows "Couldn't post. Check your connection."; only a successful post or
/// Discard close the composer, and Cancel with content (text or picked media) asks first ("Discard this story?").
@MainActor
@Observable
public final class StoryComposerModel: Identifiable {
    /// The font cycle Font style steps through, starting at display (`StoryRules.fonts`).
    nonisolated static let fontCycle = ["display", "body", "mono"]
    /// Moss, the artboard's default background.
    nonisolated static let defaultBackground = StoryRules.defaultBackground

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
    /// The last `loadGroups` read failed (MSGR-11.175-IOS): the Send to card says "Couldn't load your groups." with a
    /// Retry instead of looking like no groups; My story stays selected and Post stays usable. Cleared by a read that
    /// answers.
    public private(set) var groupsFailed = false
    /// A `loadGroups` read is in flight: at most one runs at a time, so a stale failure can never overwrite a newer
    /// answer, and Retry is disabled until it ends.
    public private(set) var isLoadingGroups = false
    /// The custom lists the Send to card lists, one row each (MSGR-23.16-IOS); empty until `loadLists` answers.
    public internal(set) var lists: [StoryListAudience] = []
    /// The New custom list editor while it is up (MSGR-23.16-IOS, StoryComposerModel+Lists.swift).
    public var listEditor: StoryListEditorModel?
    /// The selected header segment (MSGR-23.9-IOS); Text unless the composer was opened on Photo or Video.
    public internal(set) var tab: StoryComposerTab
    /// The Photo / Video tab's picked media (MSGR-23.9-IOS); released by Discard, a tab change and a successful post.
    public internal(set) var pickedMedia: StoryMedia?
    /// The picked photo once the canvas has decoded and drawn it (MSGR-11.178-IOS, `photoDecoded`); Post waits for it
    /// for these bytes, so a photo the bounded decoder rejects can never be posted unseen. Cleared when the media is
    /// released.
    public internal(set) var decodedPhoto: StoryMedia?
    /// The media's caption, cut to `StoryRules.maxCaptionLength` characters (MSGR-23.9-IOS).
    public internal(set) var caption = ""
    /// "Videos can be up to 30 seconds" after a refused video, until the next accepted pick (MSGR-23.9-IOS).
    public internal(set) var mediaError: String?
    /// The Photo / Video picker is up (MSGR-23.9-IOS).
    public var isPickingMedia = false
    /// A picked item is still loading (a movie being measured and copied); the canvas shows progress (MSGR-23.9-IOS).
    public internal(set) var isLoadingMedia = false
    /// The composer has closed — posted, discarded, cancelled or dismissed from outside. A pick that lands after this
    /// (a picker load finishing late) is refused and its file deleted, so no plaintext copy outlives the compose.
    @ObservationIgnored public internal(set) var isClosed = false
    #if DEBUG
        /// DEBUG builds only: a UI-test launch's stand-in for the PhotosPicker (`StoriesModel.composerMediaSource`).
        @ObservationIgnored var uiTestMediaSource: (@MainActor (StoryComposerTab) -> StoryMedia?)?
    #endif
    @ObservationIgnored let seams: StoryComposeSeams
    @ObservationIgnored private let onClose: @MainActor () -> Void

    public init(
        seams: StoryComposeSeams,
        initialTab: StoryComposerTab = .text,
        onClose: @escaping @MainActor () -> Void = {}
    ) {
        self.seams = seams
        tab = initialTab
        self.onClose = onClose
    }

    /// Text tab: non-blank text. Photo / Video tab: picked media, even with blank text (MSGR-23.9-IOS) — and a picked
    /// photo's bytes only once the canvas has decoded them (MSGR-11.178-IOS); a video needs no decode.
    public var canPost: Bool {
        guard !isPosting else { return false }
        guard tab != .text else { return !isTextBlank }
        guard let media = pickedMedia else { return false }
        return !Self.awaitsDecode(media) || decodedPhoto?.content == media.content
    }

    var isTextBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

    /// Reads the groups a story can go to through `StoryComposeSeams.groups`; an unreadable store lists none and sets
    /// `groupsFailed` (My story stays available), an answer clears it. A selected group that is no longer listed falls
    /// back to My story. A call while a read is already in flight returns at once without starting another.
    public func loadGroups() async {
        guard !isLoadingGroups else { return }
        isLoadingGroups = true
        defer { isLoadingGroups = false }
        let loaded: [StoryGroupAudience]
        do {
            loaded = try await seams.groups()
            groupsFailed = false
        } catch {
            loaded = []
            groupsFailed = true
        }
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

    /// Posts the story to the selected audience — the text, or on Photo / Video the picked media and its caption;
    /// success closes the composer, failure keeps everything (the selection included) and shows the failure line.
    public func post() async {
        guard canPost else { return }
        isPosting = true
        postFailed = false
        let isMedia = tab != .text
        let payload = StoryComposePayload(
            body: text, background: background, font: font, link: link, audience: audience,
            media: isMedia ? pickedMedia : nil, caption: isMedia ? postedCaption : nil
        )
        do {
            try await seams.post(payload)
            isPosting = false
            releaseMedia()
            close()
        } catch {
            isPosting = false
            postFailed = true
            if isClosed {
                // Dismissed from outside while posting: nobody can retry, so the media goes now.
                releaseMedia()
            }
        }
    }

    /// The composer's cover was dismissed from outside it (`StoriesModel.closeComposer`): nothing is posted and the
    /// picked media is released — unless a post is in flight, which still reads it and releases it when it ends.
    public func closedFromOutside() {
        isClosed = true
        isPickingMedia = false
        guard !isPosting else { return }
        releaseMedia()
    }

    /// Cancel: closes at once when nothing was typed or picked, else asks Discard this story?
    public func requestCancel() {
        guard !isPosting else { return }
        if isTextBlank, pickedMedia == nil {
            close()
        } else {
            isConfirmingDiscard = true
        }
    }

    /// Keep editing: back to the composer with everything intact.
    public func keepEditing() {
        isConfirmingDiscard = false
    }

    /// Discard: drops the story — text, link, picked media and caption — and closes.
    public func discard() {
        isConfirmingDiscard = false
        text = ""
        link = nil
        releaseMedia()
        close()
    }

    private func close() {
        isClosed = true
        onClose()
    }
}
