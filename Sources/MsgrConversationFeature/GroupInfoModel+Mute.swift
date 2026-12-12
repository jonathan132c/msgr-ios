import Foundation

/// The group's Mute notifications flag and the one write that changes it (MSGR-32.5-IOS), the seam `GroupInfoModel`
/// reads and writes the inspector's Mute tile through. `isMuted` reads the conversation's ONE observed snapshot
/// (`ConversationModel.header.contact.isMuted`, `conversations.muted`), so the tile follows what is stored; `setMuted`
/// is `ConversationMessaging.setMuted` — the same local write the contact profile's Mute notifications row makes. Both
/// are required: there is no inert default.
public struct GroupInfoMute: Sendable {
    public let isMuted: @MainActor @Sendable () -> Bool
    public let setMuted: @Sendable (Bool) async throws -> Void

    public init(
        isMuted: @escaping @MainActor @Sendable () -> Bool,
        setMuted: @escaping @Sendable (Bool) async throws -> Void
    ) {
        self.isMuted = isMuted
        self.setMuted = setMuted
    }
}

public extension GroupInfoModel {
    /// Whether the group is muted: the stored flag, never a local copy.
    var isMuted: Bool {
        mute.isMuted()
    }

    /// The Mute tile's label: "Mute" or, once the stored flag is set, "Muted".
    var muteLabel: String {
        GroupInfoPresenter.muteLabel(isMuted: isMuted)
    }

    /// Mute: writes the NEGATION OF THE STORED flag through the seam (never a local toggle), so the tile reads "Muted"
    /// only once the write reached the store and the observed snapshot said so. A write that throws sets `muteFailed`
    /// and leaves the label as it was.
    @discardableResult
    func toggleMute() -> Task<Void, Never> {
        muteFailed = false
        let muted = !isMuted
        let setMuted = mute.setMuted
        return Task { [weak self] in
            do {
                try await setMuted(muted)
            } catch {
                self?.muteFailed = true
            }
        }
    }
}
