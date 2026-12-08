import Foundation
import MsgrStorage

/// The composer's unsent text across a back-out and reopen (MSGR-4.26-IOS).
///
/// Invariants:
/// - Keyed to the conversation: the text is stored on this conversation's own row (`MessageStore.setDraft`), and a
///   reopened screen reads back only `conversationID`'s, so one chat's draft never shows in another.
/// - Written only at lifecycle points — `stop()`, which the screen's teardown (`screenDisappeared()`) and the app lock
///   run — never per keystroke, and only when it differs from what is stored or a write is still pending. While an own
///   message is being edited the user's set-aside draft (`stashedComposer`) is what is kept, never the edit buffer.
/// - Restored by `start()` into an empty composer the user has not changed, or its stash while editing, exactly as
///   stored (never trimmed), and without driving the outgoing typing indicator: restoring is not typing.
/// - Cleared at the send attempt, where `send()` already empties the composer, so the store mirrors the live screen.
/// - Never on the main actor: every draft read and write runs off it through `DraftStoreQueue`, because the process
///   shares one serial database queue (an envelope apply, or the extension holding the write lock for up to the 5 s
///   busy timeout, would otherwise freeze Back, Send or the open). The queue keeps them in the order they were asked
///   for, so a reopened screen's read always sees the write its predecessor's `stop()` queued. `storedDraft` is set
///   only once a read or write has landed.
/// - Kept out of `ConversationSnapshot`, so restoring or persisting a draft republishes nothing the list reads. Nothing
///   here reaches the network or logs.
extension ConversationModel {
    /// The model's draft bookkeeping, kept in one stored property (the class body's length limit).
    struct DraftState: Equatable {
        /// The last read or successful write, used to skip unchanged drafts once writes finish.
        var stored: String?
        /// `start()`'s off-main read has landed, so `stored` mirrors the store.
        var isLoaded = false
        /// The user (or a send) changed the composer since this model was built: a late read never overwrites it.
        var composerEdited = false
        /// Set only while the restored text is put into the composer.
        var isRestoring = false
        /// Writes already queued: a later clear or save must follow them even if it matches `stored` now.
        var pendingWrites = 0
        /// MSGR-4.31-IOS: what the last send cleared, so the field's stale re-commit of it is refused
        /// (`ConversationModel+SendClear`); kept here for the class body's length limit, never stored.
        var sendEcho: SendEcho?
    }

    /// The text that should survive the screen going away: the stashed draft while editing, else the composer's.
    var draftToPersist: String? {
        let text = stashedComposer?.draft ?? draft
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// The composer's `didSet`: only changes to the unsent draft count, never the separate edit buffer or the act of
    /// putting the stashed composer back. An edit can begin and end before the stored draft's read lands.
    func noteComposerEdited() {
        guard !draftState.isRestoring, !draftState.composerEdited,
              editingMessageID == nil, stashedComposer == nil else { return }
        draftState.composerEdited = true
    }

    /// `start()`: reads the stored draft off the main actor, then fills an empty, untouched composer (or its stash
    /// while editing). A store read that throws restores nothing. Text typed before the read lands always wins.
    func restoreDraftIfNeeded(from store: MessageStore) {
        let conversationID = conversationID
        DraftStoreQueue.run {
            try? store.draft(conversationID: conversationID)
        } completion: { [weak self] stored in
            self?.applyRestoredDraft(stored)
        }
    }

    private func applyRestoredDraft(_ stored: String?) {
        draftState.stored = stored
        draftState.isLoaded = true
        guard let stored, !draftState.composerEdited else { return }
        if let stashed = stashedComposer {
            guard stashed.draft.isEmpty else { return }
            stashedComposer = (stored, stashed.quote)
            return
        }
        guard draft.isEmpty, editingMessageID == nil else { return }
        draftState.isRestoring = true
        defer { draftState.isRestoring = false }
        draft = stored
    }

    /// `stop()`: queues the unsent text (or its clearing) when it differs from what is stored or a write is pending;
    /// before the restore read has landed, only when the user changed the composer.
    func persistDraft() {
        let text = draftToPersist
        let needsWrite = draftState.pendingWrites > 0 ||
            (draftState.isLoaded ? text != draftState.stored : draftState.composerEdited)
        guard needsWrite, let store else { return }
        writeDraft(text, to: store)
    }

    /// `send()`: the composer was just emptied by a send, so the stored draft goes too.
    func clearStoredDraft() {
        guard draftState.stored != nil || !draftState.isLoaded || draftState.pendingWrites > 0,
              let store else { return }
        writeDraft(nil, to: store)
    }

    /// Writes off the main actor; `stored` follows only a write that succeeded. Bookkeeping finishes before the next
    /// queued job, so an older read or write cannot publish its result after a newer one.
    private func writeDraft(_ text: String?, to store: MessageStore) {
        let conversationID = conversationID
        draftState.pendingWrites += 1
        DraftStoreQueue.run {
            (try? store.setDraft(text, conversationID: conversationID)) != nil
        } completion: { [weak self] saved in
            guard let self else { return }
            if saved {
                draftState.stored = text
            }
            draftState.pendingWrites -= 1
        }
    }
}

public extension ConversationModel {
    /// The draft the store last answered for this conversation (nil while none is stored or before `start()`'s read
    /// landed); observable, so a caller can wait for a queued draft write to land.
    var storedDraft: String? {
        draftState.stored
    }

    /// Whether `start()`'s off-main draft read has landed.
    var isDraftLoaded: Bool {
        draftState.isLoaded
    }

    /// MSGR-32.1-IOS: puts the text a previous screen of THIS conversation showed into this new screen's empty,
    /// non-editing composer — the shell's layout switch (compact ⇄ regular) rebuilds the screen without a back-out, so
    /// its draft would otherwise wait on the store round trip, and a read queued before the old screen's write would
    /// miss it. Restoring is not typing: the outgoing typing indicator is not driven. The text counts as the user's,
    /// so a later store read never overwrites it and `stop()` persists it. Blank text or a non-empty composer is a
    /// no-op; answers whether the composer now shows `text`.
    @discardableResult
    func restoreSessionDraft(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              draft.isEmpty, editingMessageID == nil, stashedComposer == nil else { return draft == text }
        draftState.isRestoring = true
        draft = text
        draftState.isRestoring = false
        draftState.composerEdited = true
        return true
    }

    /// MSGR-28.4-IOS: places `text` (shared from another app) into `conversationID`'s composer by appending it to the
    /// stored draft (`sharedDraft(stored:appending:)`), through the SAME ordered `DraftStoreQueue` every screen's draft
    /// read and write uses — so a screen torn down before the call has its draft written first, and a screen opened
    /// after it restores the merged text. Answers whether the draft is stored; an unknown conversation or a failed
    /// write stores nothing.
    static func placeSharedText(_ text: String, conversationID: String, store: MessageStore) async -> Bool {
        let job = DraftStoreQueue.run {
            do {
                let stored = try store.draft(conversationID: conversationID)
                let merged = sharedDraft(stored: stored, appending: text)
                if merged != stored {
                    try store.setDraft(merged, conversationID: conversationID)
                }
                return true
            } catch {
                return false
            }
        } completion: { _ in }
        return await job.value
    }

    /// The draft after a share: the shared text alone when nothing is stored, the stored draft unchanged when it
    /// already ends with the shared text (a re-placed share is not doubled), else the stored draft, a newline and it.
    nonisolated static func sharedDraft(stored: String?, appending shared: String) -> String {
        guard let stored, !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return shared }
        return stored.hasSuffix(shared) ? stored : stored + "\n" + shared
    }
}

/// MSGR-4.26-IOS: the process's draft reads and writes, run one at a time in the order they were queued, each off the
/// main actor (the `deleteForMe` pattern, `Task.detached`), so a draft never waits on the shared database queue with
/// the UI.
@MainActor
enum DraftStoreQueue {
    private static var tail: Task<Void, Never>?

    /// Runs `work` detached, then publishes its result on the main actor before the next job starts.
    @discardableResult
    static func run<Value: Sendable>(
        _ work: @escaping @Sendable () -> Value,
        completion: @escaping @MainActor @Sendable (Value) -> Void
    ) -> Task<Value, Never> {
        let previous = tail
        let job = Task<Value, Never> {
            await previous?.value
            let result = await Task.detached { work() }.value
            completion(result)
            return result
        }
        tail = Task { _ = await job.value }
        return job
    }
}
