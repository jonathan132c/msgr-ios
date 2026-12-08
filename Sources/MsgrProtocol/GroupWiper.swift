import Foundation
import MsgrAPI
import MsgrStorage

/// Removes a wiped group's notifications (MSGR-33.15-IOS): the shell's `GroupNotificationRemover` fills it with
/// `UNUserNotificationCenter`, which MsgrProtocol never imports. Data only: message ids, never a title or a body.
public protocol GroupNotificationCancelling: Sendable {
    /// Removes every delivered and pending notification routed to one of `messageIDs`.
    func cancelNotifications(messageIDs: [String]) async
}

/// No notifications to cancel: the Notification Service Extension, a UI-test launch, tests that do not observe them.
public struct NoGroupNotifications: GroupNotificationCancelling {
    public init() {}

    public func cancelNotifications(messageIDs _: [String]) async {}
}

/// What one disband confirmation did.
public enum GroupDisbandConfirmation: Equatable, Sendable {
    /// `GET /groups/{id}` answered 404: the group was wiped.
    case wiped
    /// It answered 200 or 403: the document was dropped and nothing was deleted.
    case dropped
    /// A network error (or any other answer): nothing was deleted and the disband stays pending for the next connect.
    case retryLater
}

/// The ONE wipe coordinator (MSGR-33.15-IOS, docs/content-schema.md "Group disband"; MSGR-33.4-IOS's admin disband
/// reuses `wipe`).
///
/// Invariants:
/// - A `groupDisband` is never acted on alone: `confirm` asks `GET /groups/{id}` and wipes ONLY on 404; 200 or 403
///   drop the pending disband and delete nothing; anything else (offline, a 5xx) deletes nothing and keeps it pending,
///   so `retryPending` — run on every connect — tries again.
/// - `routeFailed` wipes a group this device holds on a 404 from any group route (never on 403, 5xx or a network
///   error, and never a group it does not hold).
/// - `wipe` is `MessageStore.wipeGroup` (one transaction, attachment files after the commit) followed by removing the
///   wiped messages' delivered and pending notifications through `notifications`; it is idempotent.
/// - Network work runs here, after the envelope committed, never inside its transaction. Nothing here logs.
public actor GroupWiper: GroupDisbandHandling {
    let messages: MessageStore
    let groups: GroupStore
    let client: MsgrClient
    let notifications: any GroupNotificationCancelling
    /// The running confirmation per group (`disbandReceived` / `retryPending`), until it finishes: at most one each.
    private var inFlight: [String: Task<GroupDisbandConfirmation, Never>] = [:]
    /// The `retryPending` pass `scheduleRetry` started, until it finishes.
    private var retrying: Task<Void, Never>?

    /// `client` must carry this device's credential (the group routes are device-auth).
    public init(
        messages: MessageStore,
        groups: GroupStore,
        client: MsgrClient,
        notifications: any GroupNotificationCancelling = NoGroupNotifications()
    ) {
        self.messages = messages
        self.groups = groups
        self.client = client
        self.notifications = notifications
    }

    /// Wipes `groupID` from this device and removes its notifications. Returns what the store removed.
    @discardableResult
    public func wipe(groupID: String) async throws(MsgrStorageError) -> GroupWipe {
        let wiped = try messages.wipeGroup(id: groupID)
        if !wiped.messageIDs.isEmpty {
            await notifications.cancelNotifications(messageIDs: wiped.messageIDs)
        }
        return wiped
    }

    /// Confirms one pending disband of `groupID` (see the type's invariants).
    @discardableResult
    public func confirm(groupID: String) async -> GroupDisbandConfirmation {
        do throws(MsgrAPIError) {
            _ = try await client.fetchGroup(id: groupID.lowercased())
        } catch {
            switch error {
            case .http(status: 404, body: _):
                let wiped = try? await wipe(groupID: groupID)
                return wiped == nil ? .retryLater : .wiped
            case .http(status: 403, body: _):
                break
            default:
                return .retryLater
            }
        }
        do throws(MsgrStorageError) {
            try messages.clearGroupDisbandPending(groupID)
            return .dropped
        } catch {
            return .retryLater
        }
    }

    /// Confirms every disband still pending (the next connect after a network error, or one the Notification Service
    /// Extension recorded), oldest first. A group whose confirmation `disbandReceived` already started shares that one
    /// (`confirmation(of:)`), so a disband received during a drain is never confirmed twice. Returns each group's
    /// result.
    @discardableResult
    public func retryPending() async -> [String: GroupDisbandConfirmation] {
        guard let pending = try? messages.pendingGroupDisbands() else { return [:] }
        var results: [String: GroupDisbandConfirmation] = [:]
        for groupID in pending {
            results[groupID] = await confirmation(of: groupID).value
        }
        return results
    }

    /// Starts `retryPending` on its own task without waiting for it (the delivery path's after-drain hook must not
    /// hold the gate on the network); one at a time. `settle()` waits for it.
    public func scheduleRetry() {
        guard retrying == nil else { return }
        retrying = Task {
            await self.retryPending()
            await self.retryFinished()
        }
    }

    private func retryFinished() {
        retrying = nil
    }

    /// A group route answered `error` for `groupID`: a 404 for a group this device holds wipes it. Returns whether it
    /// wiped.
    @discardableResult
    public func routeFailed(_ error: MsgrAPIError, groupID: String) async -> Bool {
        guard case .http(status: 404, body: _) = error, (try? groups.group(id: groupID)) != nil else { return false }
        let wiped = try? await wipe(groupID: groupID)
        return wiped != nil
    }

    // MARK: - GroupDisbandHandling

    /// Starts the confirmation on its own task (the delivery gate must not wait on the network); one per group at a
    /// time. `settle()` waits for every one started.
    public func disbandReceived(groupID: String) async {
        _ = confirmation(of: groupID)
    }

    /// The ONE in-flight confirmation of `groupID`, started here unless one already runs (shared by
    /// `disbandReceived` and `retryPending`).
    private func confirmation(of groupID: String) -> Task<GroupDisbandConfirmation, Never> {
        let id = groupID.lowercased()
        if let running = inFlight[id] {
            return running
        }
        let task = Task { await self.confirmed(id) }
        inFlight[id] = task
        return task
    }

    /// Waits until every confirmation `disbandReceived` started, and any `scheduleRetry` pass, has finished.
    public func settle() async {
        while let (_, task) = inFlight.first {
            _ = await task.value
        }
        while let retrying {
            await retrying.value
        }
    }

    private func confirmed(_ groupID: String) async -> GroupDisbandConfirmation {
        let result = await confirm(groupID: groupID)
        inFlight[groupID] = nil
        return result
    }
}
