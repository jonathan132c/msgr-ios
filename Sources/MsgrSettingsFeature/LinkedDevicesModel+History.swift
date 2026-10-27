import Foundation

/// The post-link history decision (MSGR-7.6-IOS, docs/history-transfer.md).
///
/// Invariants:
/// - Nothing leaves without the owner's explicit choice: a link only raises the decision (`pendingHistoryDevice`) for
///   the device it added; Transfer history and Start fresh each call the `HistoryTransferring` seam exactly once, for
///   that device only, and never again for it.
/// - Cancel (`cancelHistoryTransfer`) or a choice for any other device (or with no link behind it) calls nothing; a
///   dialog dismissed without a button only hides it (`dismissHistoryDecision`) — nothing is sent either.
/// - A device that is no longer in the loaded list (unlinked meanwhile) gets nothing.
/// - The seam carries only the choice and the device id: no message, file or key passes through this model.
public extension LinkedDevicesModel {
    /// Transfer history was chosen for the pending device.
    func transferHistory() async {
        guard let device = pendingHistoryDevice else { return }
        await decideHistory(.transfer, for: device)
    }

    /// Start fresh was chosen for the pending device.
    func startFresh() async {
        guard let device = pendingHistoryDevice else { return }
        await decideHistory(.startFresh, for: device)
    }

    /// Cancel: nothing is sent, no archive or key is made, and no later choice is accepted for that link.
    func cancelHistoryTransfer() {
        pendingHistoryDevice = nil
        historyCandidateId = nil
    }

    /// The dialog went away (its own dismissal, which also precedes any button's task): it is only hidden.
    func dismissHistoryDecision() {
        pendingHistoryDevice = nil
    }

    /// `choice` for the decision presented for `device`. Only the device the last link added (and not yet decided or
    /// cancelled), still listed, is accepted.
    func decideHistory(_ choice: HistoryTransferChoice, for device: LinkedDeviceInfo) async {
        guard let history, !isTransferringHistory, !device.isPrimary, historyCandidateId == device.id else { return }
        pendingHistoryDevice = nil
        historyCandidateId = nil
        guard devices.contains(where: { $0.id == device.id }) else {
            notice = .historyDeviceGone
            return
        }
        isTransferringHistory = true
        defer { isTransferringHistory = false }
        do throws(HistoryTransferError) {
            try await history.complete(choice, deviceId: device.id)
            notice = choice == .transfer ? .historyTransferred : .historyStartedFresh
        } catch .recipientUnavailable {
            notice = .historyDeviceGone
        } catch {
            notice = .couldNotTransferHistory
        }
    }
}
