import MsgrStorage

extension ConversationPresenter {
    /// Whether the header and the contact profile draw the screenshot warning dot (MSGR-33.7-IOS): the snapshot's flag
    /// for a DIRECT conversation, never a group or Note to Self. The store's SQL already reads the flag by
    /// `conversations.kind = 'direct'`, so this re-checks it on the presenter's side too — a person avatar only.
    /// (A separate file: ConversationPresenter.swift is at SwiftLint's file_length.)
    static func peerAllowsScreenshots(_ snapshot: ConversationSnapshot) -> Bool {
        snapshot.peerAllowsScreenshots && !snapshot.isGroup && snapshot.id != ConversationStore.noteToSelfID
    }
}
