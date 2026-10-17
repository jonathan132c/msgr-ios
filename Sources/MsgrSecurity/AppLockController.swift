import Foundation
import Observation

/// The app lock (MSGR-4.8-IOS): while enabled, device-owner authentication is required on launch and whenever the app
/// returns to the foreground after MORE than `grace` (30 s) in the background.
///
/// Invariants:
/// - A cold launch with the lock enabled always starts locked: `backgroundedAt` lives in memory only, never persisted.
/// - Only a successful `authenticate` clears `isLocked`; a failure or a cancel keeps the lock screen up.
/// - Turning the lock off requires a successful authentication; turning it on requires that the device can
///   authenticate at all (so nobody locks themselves out of a passcode-less phone).
/// - The background stay is measured on a MONOTONIC clock (`ContinuousClock`), never the wall clock: the user (or an
///   automatic time correction) can move the wall clock back while the app is away, which would shrink the measured
///   stay and skip the lock. `ContinuousClock` keeps counting while the device sleeps and ignores wall-clock changes.
///   `SuspendingClock` and `ProcessInfo.systemUptime` are deliberately NOT used: both stop while the device sleeps,
///   so they would undercount the time away (MSGR-11.17-IOS).
/// - The clock is injected (`now`), so the 29 s / 31 s boundary is testable without waiting.
@MainActor
@Observable
public final class AppLockController {
    /// How long the app may stay in the background before returning to it asks for authentication again.
    public static let grace: TimeInterval = 30
    /// The reason the system authentication sheet shows.
    public static let unlockReason = "Unlock msgr"
    /// The reason shown when turning the lock off.
    public static let disableReason = "Turn off App lock"

    /// Whether the lock screen must cover the app.
    public private(set) var isLocked: Bool
    /// Whether the lock is on (the persisted App lock preference).
    public private(set) var isEnabled: Bool
    /// Whether an authentication is in flight (the lock screen disables its button meanwhile).
    public private(set) var isAuthenticating = false

    @ObservationIgnored private let authenticator: any DeviceOwnerAuthenticating
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private var backgroundedAt: ContinuousClock.Instant?

    public init(
        enabled: Bool,
        authenticator: any DeviceOwnerAuthenticating,
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        isEnabled = enabled
        isLocked = enabled
        self.authenticator = authenticator
        self.now = now
    }

    /// The app entered the background: remembers when, on the monotonic clock (in memory only).
    public func didEnterBackground() {
        backgroundedAt = now()
    }

    /// The app is returning to the foreground: locks when enabled and the background stay exceeded `grace`.
    public func willEnterForeground() {
        defer { backgroundedAt = nil }
        guard isEnabled, let backgroundedAt else { return }
        if backgroundedAt.duration(to: now()) > .seconds(Self.grace) {
            isLocked = true
        }
    }

    /// Whether opening the app right now would ask for authentication (MSGR-4.10-IOS hides notification previews
    /// then): enabled AND either locked, or in the background for more than `grace` — `isLocked` itself only turns on
    /// at the next `willEnterForeground`, so a long background stay must count before it. Measured on the same
    /// monotonic clock as the lock; never the wall clock.
    public var requiresAuthentication: Bool {
        guard isEnabled else { return false }
        if isLocked {
            return true
        }
        guard let backgroundedAt else { return false }
        return backgroundedAt.duration(to: now()) > .seconds(Self.grace)
    }

    /// Asks the owner to authenticate; unlocks only on success. Returns whether the app is now unlocked.
    @discardableResult
    public func unlock() async -> Bool {
        guard isLocked else { return true }
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        if await authenticator.authenticate(reason: Self.unlockReason) {
            isLocked = false
        }
        return !isLocked
    }

    /// Turns the lock on or off and returns the resulting state. On requires that the device can authenticate; off
    /// requires a successful authentication. Refused, the state is unchanged.
    @discardableResult
    public func setEnabled(_ enabled: Bool) async -> Bool {
        guard enabled != isEnabled else { return isEnabled }
        if enabled {
            guard authenticator.canAuthenticate() else { return false }
            isEnabled = true
            return true
        }
        guard await authenticator.authenticate(reason: Self.disableReason) else { return true }
        isEnabled = false
        isLocked = false
        return false
    }
}
