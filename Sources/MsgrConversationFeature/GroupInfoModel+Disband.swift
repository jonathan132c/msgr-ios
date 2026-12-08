import Foundation

/// Disband group (MSGR-33.4-IOS): the admins' destructive row raises the "Disband <name>?" alert; Cancel closes it and
/// calls nothing; Disband shows progress while the seam deletes the group, sends the documents and wipes it, then
/// `didDisband` returns the screen to the chat list. A failure keeps the group and shows the disband-specific text
/// (`GroupInfoPresenter.disbandFailureText`: a 403 "Only admins can disband this group", anything else "Couldn't
/// disband the group. Try again."). Only an admin can start it, and only one runs at a time.
public extension GroupInfoModel {
    /// The alert's title, "Disband Tenants Union?".
    var disbandTitle: String {
        GroupInfoPresenter.disbandTitle(name)
    }

    /// Whether the Disband group row is drawn: only for an admin.
    var canDisband: Bool {
        info?.isAdmin == true
    }

    /// The row's tap: raises the alert (admins only, never while a disband runs).
    func requestDisband() {
        guard canDisband, !isDisbanding else { return }
        isConfirmingDisband = true
    }

    /// The alert's Cancel: closes it; nothing is called.
    func cancelDisband() {
        isConfirmingDisband = false
    }

    /// The alert's Disband: runs the seam's disband (admins only, one at a time).
    @discardableResult
    func disband() -> Task<Void, Never>? {
        isConfirmingDisband = false
        guard canDisband, !isDisbanding else { return nil }
        isDisbanding = true
        failureText = nil
        let groups = groups
        let id = conversationID
        return Task { [weak self] in
            do {
                try await groups.disband(conversationID: id)
                self?.didDisband = true
            } catch {
                self?.failureText = GroupInfoPresenter.disbandFailureText(error)
            }
            self?.isDisbanding = false
        }
    }
}
