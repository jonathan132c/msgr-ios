import Foundation
import MsgrAPI

/// MSGR-32.8-IOS: the ONE coordinator that turns "this linked iPad is no longer linked" into an erased iPad showing the
/// link screen. Three things reach it and nothing else may erase the device:
/// - `noticeArrived()` — the server's unlink notice: the delivery socket closed with 4403 (`MessageSocket.unlinked`).
/// - `credentialRejected()` — an API request that carried the device credential was answered 401
///   (`CredentialRejectionSignal`, and the prekey lifecycle's `.notRegistered`).
/// - `confirmedUnlinkThisDevice()` — Settings › Linked devices › "Unlink this iPad", confirmed.
///
/// Invariants:
/// - It acts only on a linked device: `mode == .pad` and `deviceId >= 2`. A phone (or the primary device id) is never
///   erased from here; its 401 stays the Re-register screen.
/// - A notice wipes directly (the server closed the socket because the device row was deleted). A rejection wipes ONLY
///   after the probe re-derives it: the server's 401 is one fixed body for every auth failure, so `GET /v1/devices` is
///   sent on a client WITHOUT the signal — a 401 means the credential is revoked (wipe); a 403 (not the primary) or a
///   200 means it still authenticates, and a transport error or 5xx proves nothing: none of those wipe.
/// - The confirmed path asks the server FIRST (`DELETE /v1/devices/{id}`); 204, 401 and 404 mean nothing is left to
///   revoke remotely and the wipe follows, while a transport error, 5xx or 403 wipes NOTHING and the screen says so, so
///   the device never claims an unlink the server did not accept.
/// - Every path ends the same way, in this order: the wipe's durable marker (`beginWipe`; when it cannot be written
///   nothing stops and nothing is erased), `stopServices` (every consumer of the database stops), the ONE
///   `DeviceWipe`, then `presentLinkScreen`. The wipe runs once: concurrent or repeated triggers join the one in
///   flight, and a wiped coordinator ignores every later trigger.
/// - Nothing here logs, and nothing carries a key, id, path or status out of it.
@MainActor
final class DeviceUnlink {
    /// What the probe learned about the credential.
    enum Probe: Equatable, Sendable {
        /// 401: the server no longer knows this device.
        case revoked
        /// 200 or 403: the credential still authenticates.
        case stillLinked
        /// A transport error or any other status: nothing was learned.
        case inconclusive
    }

    /// What the server said to this device's own `DELETE /v1/devices/{id}`.
    enum RemoteDelete: Equatable, Sendable {
        /// 204, 401 or 404: the device is not (or no longer) registered there.
        case gone
        case failed
    }

    /// How a confirmed unlink ended.
    enum Outcome: Equatable {
        /// The server accepted it and this device is erased.
        case unlinked
        /// The erase ran, but something could not be deleted: the marker stays, so the next launch finishes it. The
        /// credential and the database key went first, so the device is unregistered and shows the link screen.
        case erasedIncompletely
        /// The wipe's marker could not be written, so nothing was deleted: no link screen, and a later trigger (or a
        /// retried "Unlink this iPad") erases again.
        case notErased
        /// The server did not accept the confirmed unlink: nothing was erased.
        case notUnlinked
        /// Not a linked device, or already wiped: nothing happened.
        case ignored
    }

    let mode: AccountMode
    let deviceId: Int
    private let probe: @Sendable () async -> Probe
    private let deleteThisDevice: @Sendable () async -> RemoteDelete
    /// Writes the wipe's durable marker (`DeviceWipe.begin`); false = the erase must not start.
    private let beginWipe: @Sendable () -> Bool
    private let wipe: @Sendable () -> DeviceWipe.Result
    /// Stops every consumer of the database (registered by the shell).
    var stopServices: (@MainActor () async -> Void)?
    /// Shows the link screen (registered by the shell); called once, after the last deletion.
    var presentLinkScreen: (@MainActor () -> Void)?

    private var erasing: Task<Outcome, Never>?
    private var isProbing = false
    private var isConfirming = false
    private(set) var isFinished = false

    init(
        mode: AccountMode,
        deviceId: Int,
        probe: @escaping @Sendable () async -> Probe,
        deleteThisDevice: @escaping @Sendable () async -> RemoteDelete,
        beginWipe: @escaping @Sendable () -> Bool,
        wipe: @escaping @Sendable () -> DeviceWipe.Result
    ) {
        self.mode = mode
        self.deviceId = deviceId
        self.probe = probe
        self.deleteThisDevice = deleteThisDevice
        self.beginWipe = beginWipe
        self.wipe = wipe
    }

    /// Whether this coordinator may erase the device at all.
    var isLinkedDevice: Bool {
        mode == .pad && deviceId >= 2
    }

    // MARK: - Triggers

    /// The unlink notice arrived: erase.
    @discardableResult
    func noticeArrived() async -> Outcome {
        guard isLinkedDevice, !isFinished else { return .ignored }
        return await eraseThisDevice()
    }

    /// A device-auth request was rejected with 401: erase only if the probe says the credential is revoked. A probe
    /// already in flight covers a second rejection (a drain and a prekey upload fail together).
    @discardableResult
    func credentialRejected() async -> Outcome {
        guard isLinkedDevice, !isFinished, !isProbing else { return .ignored }
        isProbing = true
        let verdict = await probe()
        isProbing = false
        guard verdict == .revoked else { return .ignored }
        return await eraseThisDevice()
    }

    /// "Unlink this iPad" was confirmed: the server first, then the same erase. A second confirmation while one is
    /// running does nothing.
    func confirmedUnlinkThisDevice() async -> Outcome {
        guard isLinkedDevice, !isFinished, !isConfirming else { return .ignored }
        isConfirming = true
        defer { isConfirming = false }
        guard await deleteThisDevice() == .gone else { return .notUnlinked }
        return await eraseThisDevice()
    }

    // MARK: - The one erase

    /// Runs the erase once: a trigger arriving while it runs joins it and gets its outcome. The task is kept after it
    /// finished, so a trigger that passed its entry check before the erase and resumes after it (a probe answering
    /// late) gets the same outcome instead of a second wipe.
    private func eraseThisDevice() async -> Outcome {
        if let erasing {
            return await erasing.value
        }
        let task = Task { await self.performErase() }
        erasing = task
        return await task.value
    }

    /// Write the marker, stop the services, erase (off the main actor), then show the link screen: the same order for
    /// every trigger.
    private func performErase() async -> Outcome {
        // The marker goes first: without it nothing is stopped, so a device that keeps its account keeps its delivery,
        // its screens and its app lock, and the next trigger runs the erase again.
        let beginWipe = beginWipe
        guard await Task.detached(operation: { beginWipe() }).value else {
            erasing = nil
            return .notErased
        }
        await stopServices?()
        NotificationRoute.shared.clear()
        // The Keychain deletes and the recursive file removal run off the main actor: a large attachment store must
        // not freeze the UI. Only the link screen below is main-actor work.
        let wipe = wipe
        let result = await Task.detached { wipe() }.value
        guard result != .notStarted else {
            // The marker written above could not be rewritten, so nothing was deleted: no link screen, and the next
            // trigger runs the erase again.
            erasing = nil
            return .notErased
        }
        isFinished = true
        // The credential and the database key are the first things the wipe removes, so even an incomplete wipe (a
        // marker is left; the next launch finishes it) leaves this device unregistered: the link screen is right.
        presentLinkScreen?()
        return result == .complete ? .unlinked : .erasedIncompletely
    }
}
