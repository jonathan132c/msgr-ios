import Foundation

/// The contact profile's "Require screenshot blocking" switch (MSGR-33.10-IOS, docs/content-schema.md "Screenshot
/// policy"), below Disappearing messages.
///
/// Invariants:
/// - The switch follows the STORED requirement (the conversation snapshot's `ownScreenshotRequirement`); while a change
///   is in flight it shows the requested value, and when the seam call returns or throws it goes back to following the
///   store — so a send that failed before anything was stored reverts, and one that failed after the local write (the
///   requirement is this device's setting, and every later text carries it again) shows what is stored.
/// - Like the Disappearing messages row, it is a message to the peer: a pending request and a blocked chat refuse it
///   (`canChangeScreenshotRequirement`), with no seam call.
public extension ContactProfileModel {
    /// The switch's position.
    var screenshotToggleOn: Bool {
        screenshotOverride ?? details.ownScreenshotRequirement
    }

    /// Whether the switch is enabled: exactly where Disappearing messages is.
    var canChangeScreenshotRequirement: Bool {
        canChangeTimer
    }

    /// Turns the requirement on or off. Nil, and no seam call, while the chat is a pending request or blocked.
    @discardableResult
    func setScreenshotRequirement(_ on: Bool) -> Task<Void, Never>? {
        guard canChangeScreenshotRequirement else { return nil }
        screenshotFailed = false
        screenshotOverride = on
        let messaging = conversation.messaging
        let conversationID = conversation.conversationID
        return Task { [weak self] in
            do {
                try await messaging.setScreenshotRequirement(on, conversationID: conversationID)
            } catch {
                self?.screenshotFailed = true
            }
            self?.screenshotOverride = nil
        }
    }
}

public extension ContactProfilePresenter {
    /// The row below Disappearing messages and its footnote (MSGR-33.10-IOS).
    static let screenshotRequirementTitle = "Require screenshot blocking"
    static let screenshotRequirementFootnote =
        "People whose device allows screenshots can't open this chat until they turn on Block screenshots."
    static let screenshotRequirementIdentifier = "contact-profile-screenshot-requirement"
    static let screenshotRequirementFootnoteIdentifier = "contact-profile-screenshot-requirement-footnote"
    /// Shown under the row when the policy could not be sent.
    static let screenshotRequirementFailedText = "Could not send this to them. Try again."
}
