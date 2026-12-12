import Foundation

/// The group conversation (MSGR-6.3-IOS): Group info from the header and @mention autocomplete over the roster, both
/// through the `GroupManaging` seam.
public extension ConversationModel {
    /// Whether this is a group conversation: the header opens Group info.
    var isGroup: Bool {
        header.isGroup
    }

    /// @mention autocomplete: the roster names matching the draft's trailing "@…" word; empty outside groups.
    var mentionCandidates: [String] {
        isGroup ? GroupInfoPresenter.mentionCandidates(draft: draft, names: rosterNames) : []
    }

    /// The Group info screen's model for this group conversation, on the same seam, avatar tint and clock. Its Mute
    /// reads this conversation's observed snapshot (`header.contact.isMuted`) and writes through
    /// `ConversationMessaging.setMuted` (MSGR-32.5-IOS), like the contact profile's.
    func makeGroupInfoModel() -> GroupInfoModel {
        let messaging = messaging
        let conversationID = conversationID
        return GroupInfoModel(
            conversationID: conversationID,
            groups: groups,
            mute: GroupInfoMute(
                isMuted: { [weak self] in self?.header.contact.isMuted ?? false },
                setMuted: { muted in try await messaging.setMuted(conversationID: conversationID, muted: muted) }
            ),
            tintIndex: header.tintIndex,
            now: now,
            calendar: presenter.calendar
        )
    }

    /// Completes the draft's trailing "@…" word with `name` (a mention candidate the composer offered).
    func insertMention(_ name: String) {
        draft = GroupInfoPresenter.completing(draft: draft, with: name)
    }
}

extension ConversationModel {
    /// Loads the group's member names once (for @mention autocomplete).
    func loadRosterIfNeeded() {
        guard isGroup, !rosterLoaded else { return }
        rosterLoaded = true
        let groups = groups
        let conversationID = conversationID
        Task { [weak self] in
            let names = await (try? groups.memberNames(conversationID: conversationID)) ?? []
            self?.rosterNames = names
        }
    }
}
