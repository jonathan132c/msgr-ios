import Foundation
import MsgrProtocol

/// The 1:1 screenshot requirement (MSGR-33.10-IOS, docs/content-schema.md "Screenshot policy"): the contact profile's
/// Require screenshot blocking switch. A group's flag is the admins' PATCH instead (`setBlockScreenshotters`,
/// LiveConversationMessaging+Groups.swift), so a group conversation refuses this call.
extension LiveConversationMessaging {
    /// Stores this account's requirement of the peer and tells the peer's devices and this account's other devices
    /// (`MessageSender.sendScreenshotPolicy`). A send that fails after the local write throws, keeping the stored
    /// value.
    func setScreenshotRequirement(_ on: Bool, conversationID: String) async throws {
        let parts = try resolve()
        guard try parts.groups.group(conversationID: conversationID) == nil else {
            throw MessageSendFailure.conversationNotFound
        }
        try await parts.sender.sendScreenshotPolicy(conversationID: conversationID, on: on)
    }
}
