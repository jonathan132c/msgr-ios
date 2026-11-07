import Foundation
import MsgrStorage

/// The composer's unsent text across a back-out and reopen (MSGR-4.26-IOS).
///
/// Invariants:
/// - Keyed to the conversation: the text is stored on this conversation's own row (`MessageStore.setDraft`), and a
///   reopened screen reads back only `conversationID`'s, so one chat's draft never shows in another.
/// - Written only at lifecycle points — `stop()`, which the screen's teardown (`screenDisappeared()`) and the app lock
///   run — never per keystroke, and only when it differs from what is stored. While an own message is being edited the
///   user's set-aside draft (`stashedComposer`) is what is kept, never the edit buffer.
/// - Restored once, by `start()`, into an empty composer that is not editing, exactly as stored (never trimmed), and
///   without driving the outgoing typing indicator: restoring is not typing.
/// - Cleared at the send attempt, where `send()` already empties the composer, so the store mirrors the live screen.
/// - Kept out of `ConversationSnapshot`, so restoring or persisting a draft republishes nothing the list reads. Nothing
///   here reaches the network or logs.
extension ConversationModel {
    /// The text that should survive the screen going away: the stashed draft while editing, else the composer's.
    var draftToPersist: String? {
        let text = stashedComposer?.draft ?? draft
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// `start()`: fills an empty, non-editing composer with the stored draft (a store read that throws restores
    /// nothing).
    func restoreDraftIfNeeded(from store: MessageStore) {
        guard let stored = try? store.draft(conversationID: conversationID) else {
            storedDraft = nil
            return
        }
        storedDraft = stored
        guard draft.isEmpty, editingMessageID == nil, stashedComposer == nil else { return }
        isRestoringDraft = true
        defer { isRestoringDraft = false }
        draft = stored
    }

    /// `stop()`: stores the unsent text (or clears it) when it differs from what is stored.
    func persistDraft() {
        let text = draftToPersist
        guard text != storedDraft, let store else { return }
        do {
            try store.setDraft(text, conversationID: conversationID)
            storedDraft = text
        } catch {
            // The conversation row is gone (deleted, reported): nothing left to keep a draft for.
        }
    }

    /// `send()`: the composer was just emptied by a send, so the stored draft goes too.
    func clearStoredDraft() {
        guard storedDraft != nil, let store else { return }
        if (try? store.setDraft(nil, conversationID: conversationID)) != nil {
            storedDraft = nil
        }
    }
}
