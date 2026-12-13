/// The avatar token columns the chat list and the conversation snapshot share (moved out of MessageStore+SQL.swift by
/// MSGR-6.16-IOS for its length limit; unchanged for direct conversations).
extension MessageStore {
    /// SQL columns for "the token of conversation `c`'s peer's profile picture" (MSGR-2.15-IOS): the peer's aci, its
    /// `profile_version` and the picture's byte length (NULL without a picture) for a direct conversation, NULL for
    /// groups and note to self — never the BLOB itself, which `PeerAvatarCache.resolve` loads only when the token
    /// changed. Shared by the conversation snapshot and the chat list, so the header and the row can never show
    /// different pictures; reading `peer_profiles.avatar` (through `length`) here also makes both live observations
    /// track it, so a fetched (or changed) picture redraws both without a relaunch. MSGR-6.16-IOS: a GROUP
    /// conversation's token is its group's id, `avatar_loaded_id` and the byte length of its `group_avatars` photo
    /// (v32), read the same way.
    static let peerAvatarTokenSQL = """
    (SELECT p.aci FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci) AS peer_aci,
        (SELECT p.profile_version FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
            AS peer_profile_version,
        (SELECT length(p.avatar) FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
            AS peer_avatar_length,
        (SELECT g.id FROM groups g WHERE c.kind = 'group' AND g.conversation_id = c.id) AS group_avatar_group,
        (SELECT g.avatar_loaded_id FROM groups g WHERE c.kind = 'group' AND g.conversation_id = c.id)
            AS group_avatar_version,
        (SELECT length(a.avatar) FROM groups g JOIN group_avatars a ON a.group_id = g.id
            WHERE c.kind = 'group' AND g.conversation_id = c.id) AS group_avatar_length
    """

    /// SQL column for "does conversation `c`'s peer allow screenshots" (MSGR-33.7-IOS): the peer's
    /// `peer_profiles.screenshots_allowed` for a DIRECT conversation, 0 for groups and note to self (the `kind` guard,
    /// so a group never shows a member's dot as its own) and for a peer with no profile row. Shared by the chat list
    /// and the conversation snapshot like the avatar token, and — because it reads `peer_profiles` — both live
    /// observations re-emit when a profile fetch changes the flag, with no reopen.
    static let peerScreenshotFlagSQL = """
    COALESCE((SELECT p.screenshots_allowed FROM peer_profiles p
        WHERE c.kind = 'direct' AND p.aci = c.recipient_aci), 0) AS peer_screenshots_allowed
    """
}
