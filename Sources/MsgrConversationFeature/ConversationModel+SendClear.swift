import Foundation

/// MSGR-4.31-IOS: the composer is empty after EVERY send, whatever the text field does after it.
///
/// `send()` empties `draft` synchronously, before anything suspends. The field (`TextField(axis: .vertical)`, a
/// UIKit text view under SwiftUI) can still be holding uncommitted input at that moment — QuickType's pending
/// autocorrection, IME marked text, dictation — and commits it back through its binding AFTER the model cleared,
/// putting the sent text back into the composer. That re-commit arrived intermittently, which is the reported bug.
///
/// Invariants:
/// - The field writes only through `composerText`; every other writer (restore, edit, mentions, tests) sets `draft`.
/// - Only the FIRST field write after a send is examined, only within `sendEchoWindow` of that send on the injected
///   clock, and only into a composer that is still empty. It is refused when it is the sent text again: the draft as
///   it was sent, the sent body, or the sent body with only its last word changed (an autocorrection committed on the
///   way out). Anything else — the user's next keystroke, a paste of other text — is applied and ends the check, so
///   text typed after initiating a send always survives.
/// - A single-character write is never refused: a keystroke into the emptied field always lands.
/// - A write equal to the current draft changes nothing and leaves the check armed.
/// - Nothing here touches the stored draft, the typing throttle or the link-preview debounce, and nothing logs.
extension ConversationModel {
    /// What the last send cleared, and when.
    struct SendEcho: Equatable {
        /// The draft exactly as it was when Send was tapped.
        let typed: String
        /// The trimmed text that was sent.
        let body: String
        let clearedAt: Date
    }

    /// How long after a send the field's stale re-commit is still expected (it lands within the same run loop pass
    /// or the next few, far below the time a person needs to retype the message).
    static let sendEchoWindow: TimeInterval = 1

    /// `send()`, in the same synchronous turn, just before it empties the composer: remembers the draft as sent.
    func armSendEcho(body: String) {
        draftState.sendEcho = SendEcho(typed: draft, body: body, clearedAt: now())
    }

    /// The field's write: applied unless it is the stale re-commit of the text the last send just cleared.
    func acceptComposerText(_ text: String) {
        guard text != draft else { return }
        if let echo = draftState.sendEcho {
            draftState.sendEcho = nil
            if draft.isEmpty, now().timeIntervalSince(echo.clearedAt) <= Self.sendEchoWindow, echo.isEcho(of: text) {
                return
            }
        }
        draft = text
    }
}

extension ConversationModel.SendEcho {
    /// Whether `text` is the sent text coming back rather than new input.
    func isEcho(of text: String) -> Bool {
        guard text.count > 1 else { return false }
        if text == typed {
            return true
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == body {
            return true
        }
        guard let sentHead = Self.headBeforeLastWord(body), let head = Self.headBeforeLastWord(trimmed) else {
            return false
        }
        return head == sentHead
    }

    /// Everything before the last whitespace-separated word, or nil for a one-word text.
    private static func headBeforeLastWord(_ text: String) -> Substring? {
        guard let split = text.lastIndex(where: \.isWhitespace) else { return nil }
        let head = text[..<split]
        return head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : head
    }
}

public extension ConversationModel {
    /// The composer field's binding (MSGR-4.31-IOS): reads `draft`, writes through `acceptComposerText`, which refuses
    /// the field's stale re-commit of the text a send just cleared.
    var composerText: String {
        get { draft }
        set { acceptComposerText(newValue) }
    }
}
