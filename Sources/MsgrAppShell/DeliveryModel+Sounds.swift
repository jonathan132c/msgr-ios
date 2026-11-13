import Foundation
import MsgrStorage
#if canImport(UIKit)
    import UIKit
#endif

/// The in-app incoming cue's collaborators and state, held by `DeliveryModel` (MSGR-20.8-IOS): the player (none:
/// silent), the application's own active state, the monotonic clock of the coalescing window and the instant the last
/// cue played. Main-actor only, so the window is decided at play time without a race.
@MainActor
final class IncomingSoundCue {
    let sounds: (any MessageSounding)?
    let applicationIsActive: @MainActor () -> Bool
    let clock: @Sendable () -> ContinuousClock.Instant
    var lastPlayed: ContinuousClock.Instant?
    /// The newest started cue decision; each one waits for the one before it, so they run in arrival order.
    var pending: Task<Void, Never>?

    init(
        sounds: (any MessageSounding)?,
        applicationIsActive: @escaping @MainActor () -> Bool,
        clock: @escaping @Sendable () -> ContinuousClock.Instant
    ) {
        self.sounds = sounds
        self.applicationIsActive = applicationIsActive
        self.clock = clock
    }

    /// The live application state: active only while UIKit says so; a build without UIKit is never active.
    static func liveApplicationIsActive() -> Bool {
        #if canImport(UIKit)
            UIApplication.shared.applicationState == .active
        #else
            false
        #endif
    }

    /// Whether a cue played within `window` of now (nothing recorded).
    func isCoalesced(window: Duration) -> Bool {
        guard let lastPlayed else { return false }
        return lastPlayed.duration(to: clock()) < window
    }

    /// Admits a cue now unless one played within `window`, recording the admitted one.
    func admit(window: Duration) -> Bool {
        guard !isCoalesced(window: window) else { return false }
        lastPlayed = clock()
        return true
    }
}

/// MSGR-20.8-IOS: the in-app incoming cue of `DeliveryModel.newText`. A stored incoming message plays
/// `message_incoming` through `MessageSounding` ONLY while:
/// - the app is active — the model was foregrounded and `UIApplication.shared.applicationState == .active`, checked
///   before AND after the off-main lookup (a background or inactive app gets no in-app sound; its banner keeps the
///   named system-notification sound, MSGR-20.7-IOS);
/// - the app lock does not require authentication — the shell's live controller, else the stored App lock flag,
///   failing CLOSED (an unreadable flag is locked, so silent), the same mapping as the preview gate; a controller
///   requiring authentication drops the message before any read, and the stored flag is read only without a
///   controller (MSGR-11.147-IOS);
/// - the conversation is eligible (`IncomingSoundContext.isSoundEligible`: unmuted, or a muted group mentioning the
///   current user);
/// - no cue played in the last `incomingSoundWindow` on the injected clock — decided on the main actor at play time,
///   so a drain of several messages within one second sounds once.
/// It is independent of the banner path (posted, suppressed, or extension-announced), of the preview setting and of
/// which conversation is open: the model has no open-conversation input, so the open chat sounds like any other.
/// Nothing here logs; the cue carries no message data.
extension DeliveryModel {
    /// The coalescing window: at most one incoming cue per second.
    static let incomingSoundWindow: Duration = .seconds(1)

    /// What the cue decision needs from the database, read off the main actor: the message's sound context (nil for
    /// an outgoing or gone message) and the stored App lock flag (nil when unreadable, and nil when it was not read
    /// because the shell's live controller decides — MSGR-11.147-IOS).
    struct SoundInputs: Equatable, Sendable {
        let context: IncomingSoundContext?
        let storedAppLock: Bool?
    }

    /// Whether the app is active right now: foregrounded by the shell and active by the application's own state.
    var isActiveForSound: Bool {
        isAppActive && soundCue.applicationIsActive()
    }

    /// Reads the cue inputs on a detached task: both are synchronous database reads that can wait behind an
    /// envelope's write. `storedAppLock` is nil when the caller already knows the stored flag is not needed (an
    /// attached controller decides, MSGR-11.147-IOS), so that read is skipped and `SoundInputs.storedAppLock` is nil.
    nonisolated static func soundInputs(
        messageID: String,
        storedAppLock: (@Sendable () -> Bool?)?,
        lookup: @escaping @Sendable (String) -> IncomingSoundContext?
    ) async -> SoundInputs {
        await Task.detached {
            SoundInputs(context: lookup(messageID), storedAppLock: storedAppLock?())
        }.value
    }

    /// Starts the cue decision for `messageID` WITHOUT awaiting it: `DeliveryCoordinator.process` awaits `onNewText`
    /// before it acks, so the cue's database read must never hold the ack or the drain. A cue inside the window, or
    /// one arriving while the attached app lock controller requires authentication, is dropped here on the main
    /// actor, before any task is chained or any read runs (MSGR-11.147-IOS: an ineligible-by-lock message costs no
    /// read). A message arriving locked stays silent even if the app is unlocked a moment later — the silent
    /// direction; the next message after the unlock sounds.
    func startIncomingSound(messageID: String) {
        guard soundCue.sounds != nil, appLock?.requiresAuthentication != true,
              !soundCue.isCoalesced(window: Self.incomingSoundWindow)
        else { return }
        let previous = soundCue.pending
        soundCue.pending = Task { [weak self] in
            await previous?.value
            await self?.playIncomingSoundIfEligible(messageID: messageID)
        }
    }

    /// Waits until every cue decision started so far has finished (tests wait on it instead of a sleep).
    func incomingSoundSettled() async {
        await soundCue.pending?.value
    }

    /// Plays the incoming cue for `messageID` when every condition above holds. The stored App lock flag is read only
    /// when no controller is attached (decided here on the main actor, MSGR-11.147-IOS); the lock is still re-checked
    /// after the read, since it can change while suspended. A controller that goes away during the read leaves no
    /// stored flag to fall back on, so the decision fails closed (silent).
    func playIncomingSoundIfEligible(messageID: String) async {
        guard let sounds = soundCue.sounds, let parts, isActiveForSound,
              !soundCue.isCoalesced(window: Self.incomingSoundWindow)
        else { return }
        let messages = parts.messages
        let localAci = parts.localAci
        let inputs = await Self.soundInputs(
            messageID: messageID,
            storedAppLock: appLock == nil ? storedAppLock : nil,
            lookup: { try? messages.incomingSoundContext(messageID: $0, localAci: localAci) }
        )
        // The lookup suspended: the app may have left the foreground meanwhile.
        guard isActiveForSound, inputs.context?.isSoundEligible == true else { return }
        let requiresAuthentication = appLock.map(\.requiresAuthentication) ?? inputs.storedAppLock
        guard requiresAuthentication == false, soundCue.admit(window: Self.incomingSoundWindow) else { return }
        await sounds.playIncoming()
    }
}
