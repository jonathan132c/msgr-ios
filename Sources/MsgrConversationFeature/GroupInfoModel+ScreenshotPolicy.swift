import Foundation
import MsgrStorage

/// The group's "Require screenshot blocking" switch (MSGR-33.10-IOS, docs/content-schema.md "Screenshot policy"): an
/// admin's PATCH of the relay's plaintext `blockScreenshotters` flag, shown in the Permissions card.
///
/// Invariants:
/// - Only an active (non-pending) admin changes it; a member's switch is disabled and `setBlockScreenshotters` makes
///   no seam call.
/// - Optimistic: the switch shows the requested value while the seam call runs, and on ANY throw reverts to the stored
///   value. A 403 (`GroupActionError.notAllowed`) says "Only admins can change this"; any other failure uses the
///   screen's generic failure text.
public extension GroupInfoModel {
    /// Whether this account may change the requirement (an active admin).
    var canChangeScreenshotRequirement: Bool {
        info.map { $0.isAdmin && !$0.isPending } ?? false
    }

    /// The switch's position: the requested value while a change is in flight, else the stored one.
    var screenshotToggleOn: Bool {
        screenshotOverride ?? info?.blockScreenshotters ?? false
    }

    /// Requires (or stops requiring) every member's device to block screenshots. Nil, and no seam call, for a member.
    @discardableResult
    func setBlockScreenshotters(_ on: Bool) -> Task<Void, Never>? {
        guard canChangeScreenshotRequirement else { return nil }
        failureText = nil
        screenshotOverride = on
        let groups = groups
        let id = conversationID
        return Task { [weak self] in
            do {
                try await groups.setBlockScreenshotters(on, conversationID: id)
            } catch {
                self?.screenshotOverride = nil
                self?.failureText = GroupInfoPresenter.screenshotFailureText(error)
            }
            await self?.load()
            self?.screenshotOverride = nil
        }
    }
}

public extension GroupInfoPresenter {
    /// The Permissions card's switch row (MSGR-33.10-IOS).
    static let screenshotToggleTitle = "Require screenshot blocking"
    /// The member's footnote under the disabled switch, and the text a 403 shows.
    static let adminOnlyChangeText = "Only admins can change this"
    static let screenshotToggleIdentifier = "group-screenshot-requirement"
    static let screenshotFootnoteIdentifier = "group-screenshot-requirement-footnote"

    /// The text for a failed requirement change: a 403 says only admins may, anything else the generic failure.
    static func screenshotFailureText(_ error: any Error) -> String {
        (error as? GroupActionError) == .notAllowed ? adminOnlyChangeText : failureText(error)
    }
}
