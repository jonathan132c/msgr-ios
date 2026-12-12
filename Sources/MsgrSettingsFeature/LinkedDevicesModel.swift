import Foundation
import MsgrCore
import Observation

/// The Linked devices screen's state (MSGR-7.3-IOS), macOS-buildable so every behaviour is pinned by `swift test`.
///
/// Invariants:
/// - `devices` is the last `GET /devices` answer, this phone included; `count` is "N" of "Linked devices N of 5" and
///   every change to it is reported through `onCountChanged` (the Privacy row follows). Only non-primary devices are
///   listed (`rows`) and only they can be unlinked.
/// - At `limit` (5) devices Link new device is disabled and the screen says "You've reached the limit of 5 devices";
///   a 409 from the server says the same.
/// - A scanned code is parsed by MsgrCore's `LinkingQRPayload` BEFORE any request; anything it refuses shows "That's
///   not a msgr linking code" and sends nothing.
/// - Linking exports this account's identity key pair to the scanned device, so a parsed code only raises the
///   "Link this device?" confirmation (`pendingLink`); nothing is sent until it is accepted (`confirmLink`), and a
///   cancelled confirmation (`cancelLink`) sends nothing (MSGR-11.37-IOS).
/// - Unlink happens only after the confirmation (`requestUnlink` → `confirmUnlink`): `DELETE /devices/{id}`, and the
///   row disappears only once the server answered 2xx.
/// - After a successful link the screen polls `GET /devices` every `pollInterval` until a device that was not there
///   before appears ("Linked: <name>"); otherwise "The other device didn't finish linking". The poll stops once
///   `pollTimeout` has passed on the injected `now` clock OR in total requested sleeps, whichever comes first, so a
///   slow `GET /devices` cannot stretch the budget (MSGR-11.37-IOS). The waits go through the injected `sleep` and
///   the clock through `now`, so tests never wait on a real clock.
/// - A first load that failed can be retried on screen (`shouldOfferRetry`).
/// - MSGR-32.15-IOS: in `.thisDevice` scope (a linked device) the model is read-only: `linkedDevices` is empty (the
///   phone's list is never shown, and `devices` keeps only this device's own entry), `canLinkNewDevice` is false and
///   scanning, linking and unlinking send nothing (`LinkedDevicesModel+Scope.swift` holds this device's own status).
/// - MSGR-32.8-IOS: with a `thisDevice` seam (a linked iPad; the shell decides by account mode, never width) the screen
///   offers "Unlink this iPad": `requestUnlinkThisDevice` only raises the confirmation, `cancelUnlinkThisDevice` calls
///   nothing, and `confirmUnlinkThisDevice` hands the confirmed action to the seam, which asks the server first and
///   erases the device only after it answered (LinkedDevicesModel+ThisDevice.swift). Without the seam none of it is
///   offered.
/// - Nothing here logs; no key or code passes through this model (the `DeviceLinking` seam takes the parsed payload).
@MainActor
@Observable
public final class LinkedDevicesModel {
    /// The most devices an account may have, the phone included.
    public nonisolated static let limit = 5

    /// What the screen says after an action. Static copy; never a key, code or address.
    public enum Notice: Equatable, Sendable {
        case limitReached
        case notALinkingCode
        case didNotFinish
        case linked(name: String)
        case couldNotLoad
        case couldNotUnlink
        /// MSGR-32.8-IOS: "Unlink this iPad" was refused or never reached the server; nothing was erased.
        case couldNotUnlinkThisDevice
        case couldNotLink
        /// MSGR-7.6-IOS: the history decision's outcomes.
        case historyTransferred
        case historyStartedFresh
        case historyDeviceGone
        case couldNotTransferHistory

        public var message: String {
            switch self {
            case .limitReached: "You've reached the limit of \(LinkedDevicesModel.limit) devices"
            case .notALinkingCode: LinkingQRPayloadError.message
            case .didNotFinish: "The other device didn't finish linking"
            case let .linked(name): "Linked: \(name)"
            case .couldNotLoad: "Could not load your devices. Check your connection and try again."
            case .couldNotUnlink: "Could not unlink that device. Try again."
            case .couldNotUnlinkThisDevice: LinkedDevicesPresenter.couldNotUnlinkThisDeviceText
            case .couldNotLink: "Could not link that device. Try again."
            case .historyTransferred: "Message history sent to your new device"
            case .historyStartedFresh: "Your new device starts without message history"
            case .historyDeviceGone: "That device is no longer linked. No history was sent."
            case .couldNotTransferHistory: "Could not send your message history. Nothing was shared."
            }
        }

        /// Whether it reports a success rather than a problem.
        public var isSuccess: Bool {
            switch self {
            case .linked, .historyTransferred, .historyStartedFresh: true
            default: false
            }
        }
    }

    /// Every device of the account, this phone included (empty until loaded).
    public private(set) var devices: [LinkedDeviceInfo] = []
    /// Whether `GET /devices` has answered at least once.
    public private(set) var hasLoaded = false
    public private(set) var isLoading = false
    /// Whether a link (request + wait for the new device) is in flight.
    public private(set) var isLinking = false
    /// The last notice, shown under the header.
    public internal(set) var notice: Notice?
    /// Whether the camera scanner is up.
    public var isScanning = false
    /// The device awaiting the unlink confirmation.
    public var pendingUnlink: LinkedDeviceInfo?
    /// The scanned, parsed code awaiting the "Link this device?" confirmation. Never raw QR text.
    public var pendingLink: LinkingQRPayload?
    /// MSGR-7.6-IOS: the device the last link added, awaiting the owner's history decision (Transfer history / Start
    /// fresh / Cancel). Only set when a history service is installed.
    public internal(set) var pendingHistoryDevice: LinkedDeviceInfo?
    /// Whether a history decision is being carried out.
    public internal(set) var isTransferringHistory = false
    /// MSGR-32.8-IOS: "Unlink this iPad" is awaiting its confirmation (LinkedDevicesModel+ThisDevice.swift).
    public var pendingUnlinkThisDevice = false
    /// Whether the confirmed "Unlink this iPad" is being carried out.
    public internal(set) var isUnlinkingThisDevice = false
    /// The only device id a history decision may be made for: the one the last link added, until a decision or
    /// Cancel. Survives the dialog's own dismissal (which runs before its button's task).
    @ObservationIgnored var historyCandidateId: Int?

    /// MSGR-32.15-IOS: whose list this screen shows (the shell derives it from `SettingsRowBuilder`).
    @ObservationIgnored let scope: LinkedDevicesScope
    @ObservationIgnored private let listing: any DeviceListing
    @ObservationIgnored private let linking: any DeviceLinking
    @ObservationIgnored let history: (any HistoryTransferring)?
    /// MSGR-32.8-IOS: erases THIS device after the server call; nil = the row is not offered (a phone).
    @ObservationIgnored let thisDevice: (any ThisDeviceUnlinking)?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let pollTimeout: Duration
    @ObservationIgnored private let onCountChanged: @MainActor (Int) -> Void

    /// `onCountChanged` receives the device count after every successful load and unlink (the Privacy row's N).
    /// `now` is the wall clock the post-link poll budget is measured on. `history` (MSGR-7.6-IOS) carries out the
    /// owner's history decision after a link; without one no decision is offered and no history ever leaves.
    public init(
        listing: any DeviceListing,
        linking: any DeviceLinking,
        history: (any HistoryTransferring)? = nil,
        scope: LinkedDevicesScope = .account,
        thisDevice: (any ThisDeviceUnlinking)? = nil,
        pollInterval: Duration = .seconds(2),
        pollTimeout: Duration = .seconds(60),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = Date.init,
        onCountChanged: @escaping @MainActor (Int) -> Void = { _ in }
    ) {
        self.listing = listing
        self.linking = linking
        self.history = history
        self.scope = scope
        self.thisDevice = thisDevice
        self.pollInterval = pollInterval
        self.pollTimeout = pollTimeout
        self.sleep = sleep
        self.now = now
        self.onCountChanged = onCountChanged
    }

    /// The number of devices, this phone included.
    public var count: Int {
        devices.count
    }

    /// The listed rows: every device but this phone, in id order.
    public var linkedDevices: [LinkedDeviceInfo] {
        guard !isThisDeviceScope else { return [] }
        return devices.filter { !$0.isPrimary }.sorted { $0.id < $1.id }
    }

    /// Whether the account is at the device limit.
    public var isAtLimit: Bool {
        count >= Self.limit
    }

    /// Whether Link new device can be tapped. Not while a history decision is carried out (MSGR-7.6-IOS): a link
    /// finishing then would raise a decision for its device that could not run until the transfer ended.
    public var canLinkNewDevice: Bool {
        !isThisDeviceScope && hasLoaded && !isAtLimit && !isLinking && !isTransferringHistory
    }

    /// The limit copy while at the limit (shown beside the disabled button), else nil. A linked device never links.
    public var limitMessage: String? {
        isAtLimit && !isThisDeviceScope ? Notice.limitReached.message : nil
    }

    /// Whether the first `GET /devices` is still in flight (the screen shows its loading row).
    public var showsLoading: Bool {
        !hasLoaded && isLoading
    }

    /// Whether the screen offers "Try again": the first load failed and nothing is loading now.
    public var shouldOfferRetry: Bool {
        !hasLoaded && !isLoading && notice == .couldNotLoad
    }

    /// Whether the loaded account has no device but this phone (the screen shows its empty state).
    public var showsEmptyState: Bool {
        !isThisDeviceScope && hasLoaded && linkedDevices.isEmpty
    }

    // MARK: Loading

    /// Reads `GET /devices`.
    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await apply(listing.devices())
            if notice == .couldNotLoad {
                notice = nil
            }
        } catch {
            notice = .couldNotLoad
        }
    }

    // MARK: Unlinking

    /// A swipe asked to unlink `deviceId`: the confirmation comes up. The phone itself is never offered.
    public func requestUnlink(deviceId: Int) {
        guard !isThisDeviceScope else { return }
        pendingUnlink = devices.first { $0.id == deviceId && !$0.isPrimary }
    }

    /// The confirmation was dismissed: nothing is sent.
    public func cancelUnlink() {
        pendingUnlink = nil
    }

    /// The confirmation was accepted: `DELETE /devices/{id}`; the row goes only after a 2xx. Returns whether it went.
    @discardableResult
    public func confirmUnlink() async -> Bool {
        guard let device = pendingUnlink else { return false }
        return await confirmUnlink(device)
    }

    /// The confirmation presented for `device` was accepted. The screen passes the device its dialog was presented
    /// for, because dismissing the dialog clears `pendingUnlink` (through `cancelUnlink`) before the button's task
    /// runs. Only a listed, non-primary device is unlinked; the row goes only after a 2xx. Returns whether it went.
    @discardableResult
    public func confirmUnlink(_ device: LinkedDeviceInfo) async -> Bool {
        guard !isThisDeviceScope, !device.isPrimary, devices.contains(where: { $0.id == device.id }) else {
            return false
        }
        pendingUnlink = nil
        do {
            try await listing.unlink(deviceId: device.id)
        } catch {
            notice = .couldNotUnlink
            return false
        }
        apply(devices.filter { $0.id != device.id })
        if historyCandidateId == device.id {
            pendingHistoryDevice = nil
            historyCandidateId = nil
        }
        if notice == .couldNotUnlink {
            notice = nil
        }
        return true
    }

    // MARK: Linking

    /// Link new device was tapped: the scanner comes up (only while under the limit).
    public func beginScanning() {
        guard !isThisDeviceScope else { return }
        guard canLinkNewDevice else {
            if isAtLimit {
                notice = .limitReached
            }
            return
        }
        notice = nil
        isScanning = true
    }

    /// The scanner read `text`: parse it, and when it is a msgr linking code raise the "Link this device?"
    /// confirmation. Nothing is sent here — linking exports the identity key pair, so it waits for `confirmLink`.
    public func scanned(_ text: String) {
        isScanning = false
        guard !isThisDeviceScope else { return }
        do {
            pendingLink = try LinkingQRPayload(text)
        } catch {
            pendingLink = nil
            notice = .notALinkingCode
        }
    }

    /// The link confirmation was dismissed: nothing is sent.
    public func cancelLink() {
        pendingLink = nil
    }

    /// The link confirmation was accepted: links the pending code. Returns without sending when none is pending.
    public func confirmLink() async {
        guard let payload = pendingLink else { return }
        await confirmLink(payload)
    }

    /// The confirmation presented for `payload` was accepted. The screen passes the payload its dialog was presented
    /// for, because dismissing the dialog clears `pendingLink` (through `cancelLink`) before the button's task runs.
    public func confirmLink(_ payload: LinkingQRPayload) async {
        pendingLink = nil
        await link(payload)
    }

    /// Links the device that showed `payload`, then waits for it to appear in `GET /devices`.
    public func link(_ payload: LinkingQRPayload) async {
        guard !isThisDeviceScope, !isLinking, !isTransferringHistory else { return }
        guard !isAtLimit else {
            notice = .limitReached
            return
        }
        isLinking = true
        defer { isLinking = false }
        notice = nil
        let before = Set(devices.map(\.id))
        do throws(DeviceLinkError) {
            try await linking.link(payload)
        } catch .limitReached {
            notice = .limitReached
            return
        } catch {
            notice = .couldNotLink
            return
        }
        guard let added = await waitForNewDevice(after: before) else {
            notice = .didNotFinish
            return
        }
        notice = .linked(name: LinkedDevicesPresenter.displayName(added))
        if history != nil, !added.isPrimary {
            pendingHistoryDevice = added
            historyCandidateId = added.id
        }
    }

    /// Polls `GET /devices` every `pollInterval` until a device whose id is not in `before` appears, and returns it.
    /// The budget is `pollTimeout` of wall-clock time on `now` (a slow `GET /devices` counts against it), and never
    /// more than `pollTimeout` of requested sleeps; at least one attempt is always made. Nil when none appeared.
    private func waitForNewDevice(after before: Set<Int>) async -> LinkedDeviceInfo? {
        let start = now()
        let budget = Self.seconds(pollTimeout)
        var slept = Duration.zero
        repeat {
            do {
                try await sleep(pollInterval)
            } catch {
                return nil
            }
            slept += pollInterval
            if let current = try? await listing.devices() {
                apply(current)
                if let added = current.first(where: { !before.contains($0.id) }) {
                    return added
                }
            }
        } while slept < pollTimeout && now().timeIntervalSince(start) < budget
        return nil
    }

    private nonisolated static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }

    /// In `.thisDevice` scope only this device's own entry is kept: a linked device never holds the phone's list.
    private func apply(_ devices: [LinkedDeviceInfo]) {
        let previous = hasLoaded ? count : nil
        if case let .thisDevice(id) = scope {
            self.devices = devices.filter { $0.id == id }
        } else {
            self.devices = devices
        }
        hasLoaded = true
        if previous != count, !isThisDeviceScope {
            onCountChanged(count)
        }
    }
}
