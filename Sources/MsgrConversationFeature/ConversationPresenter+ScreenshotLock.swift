import Foundation

/// The locked conversation's copy (MSGR-33.10-IOS): shown instead of the messages and the composer while the other side
/// requires screenshot blocking and this device's Block screenshots is off. Pure strings, so the presenter tests and
/// the UI test pin exactly what the card says.
public extension ConversationPresenter {
    /// The card's title.
    static let screenshotLockTitle = "Screenshots are allowed on this device"
    /// The card's button: switches Block screenshots on and unlocks the chat at once.
    static let screenshotLockButton = "Turn on Block screenshots"
    static let screenshotLockIdentifier = "conversation-screenshot-lock"
    static let screenshotLockTitleIdentifier = "conversation-screenshot-lock-title"
    static let screenshotLockButtonIdentifier = "conversation-screenshot-lock-button"

    /// The card's body: "<Name> only shares this chat with devices that block screenshots." for a 1:1 chat, the group's
    /// admins' line for a group.
    static func screenshotLockBody(name: String, isGroup: Bool) -> String {
        isGroup
            ? "This group's admins only share it with devices that block screenshots."
            : "\(name) only shares this chat with devices that block screenshots."
    }
}

public extension ConversationModel {
    /// Whether the OTHER side's screenshot requirement applies to this conversation (MSGR-33.10-IOS): the peer's in a
    /// 1:1 chat, the group's flag in a group. The view locks the chat when it holds while Block screenshots is off.
    var screenshotRequirementApplies: Bool {
        header.screenshotRequirementApplies
    }

    /// The lock's truth table, in one place: locked exactly while the requirement applies and this device allows
    /// screenshots (`blockScreenshots` false).
    func isScreenshotLocked(blockScreenshots: Bool) -> Bool {
        screenshotRequirementApplies && !blockScreenshots
    }

    /// Whether the lock card replaces the messages, decided by the model from the SAME header the snapshot apply sets
    /// before it reports read, and from `deviceBlocksScreenshots` (the device's Block screenshots, fed by the view, and
    /// `false` until the view confirms it is on — fail closed). So even a locked chat's first snapshot reports nothing
    /// read.
    var isContentLocked: Bool {
        isScreenshotLocked(blockScreenshots: deviceBlocksScreenshots)
    }
}
