import Foundation
import MsgrStorage

/// MSGR-23.6-IOS: the reply bar's state (design/msgr/StoryViewer.dc.html's reply field and three React buttons). A
/// focused field holds the story exactly as a long press does (`changeRunning`); Send and React are the viewer's only
/// sends, each ONE document to the current story's author through the seams (`sendReply` / `sendReaction`) — never to
/// a group, never on viewing alone.
public extension StoryViewerModel {
    /// The three React buttons, in the artboard's order.
    static let reactions = ["❤️", "😂", "🔥"]

    /// MSGR-23.17-IOS: playing the account's own stories (`StoryStore.ownRowID`, opened from the My story card): no
    /// reply bar, no React, no Go to chat — nothing is ever sent to yourself — and no viewed state is written (the own
    /// items arrive already viewed).
    var isOwn: Bool {
        row?.id == StoryStore.ownRowID
    }

    /// "Reply to <First name>…" for the current story's author (its row's name while the story is loading).
    var replyPlaceholder: String {
        StoryViewerPresenter.replyPlaceholder(name: current?.authorName ?? row?.name)
    }

    /// The reply field gained (`true`) or lost focus: the story's time stops until focus ends.
    func setReplyFocused(_ focused: Bool) {
        changeRunning { isReplyFocused = focused }
    }

    /// Send: the trimmed reply goes to the current story's author; the field clears once it went out and keeps the
    /// text when it did not. Blank text, no story or a send in flight does nothing.
    func sendReply() async {
        let body = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isSendingReply, !isOwn, let story = current else { return }
        isSendingReply = true
        defer { isSendingReply = false }
        do {
            try await seams.sendReply(story.authorAci, story.timestamp, body)
            replyText = ""
        } catch {
            // The typed reply stays for another try; nothing is logged.
        }
    }

    /// React `emoji` (one of `reactions`): one reaction with `story: true` to the current story's author.
    func react(_ emoji: String) async {
        guard Self.reactions.contains(emoji), !isSendingReply, !isOwn, let story = current else { return }
        isSendingReply = true
        defer { isSendingReply = false }
        try? await seams.sendReaction(story.authorAci, story.timestamp, emoji)
    }
}
