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

    /// Admits a cue now unless one played within `window`, recording the admitted one.
    func admit(window: Duration) -> Bool {
        let now = clock()
        if let lastPlayed, lastPlayed.duration(to: now) < window {
            return false
        }
        lastPlayed = now
        return true
    }
}

/// MSGR-20.8-IOS: the in-app incoming cue of `DeliveryModel.newText`. A stored incoming message plays
/// `message_incoming` through `MessageSounding` ONLY while:
/// - the app is active — the model was foregrounded and `UIApplication.shared.applicationState == .active`, checked
///   before AND after the off-main lookup (a background or inactive app gets no in-app sound; its banner keeps the
///   named system-notification sound, MSGR-20.7-IOS);
/// - the app lock does not require authentication — the shell's live controller, else the stored App lock flag,
///   failing CLOSED (an unreadable flag is locked, so silent), the same mapping as the preview gate;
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
    /// an outgoing or gone message) and the stored App lock flag (nil when unreadable).
    struct SoundInputs: Equatable, Sendable {
        let context: IncomingSoundContext?
        let storedAppLock: Bool?
    }

    /// Whether the app is active right now: foregrounded by the shell and active by the application's own state.
    var isActiveForSound: Bool {
        isAppActive && soundCue.applicationIsActive()
    }

    /// Reads the cue inputs on a detached task: both are synchronous database reads that can wait behind an
    /// envelope's write.
    nonisolated static func soundInputs(
        messageID: String,
        storedAppLock: @escaping @Sendable () -> Bool?,
        lookup: @escaping @Sendable (String) -> IncomingSoundContext?
    ) async -> SoundInputs {
        await Task.detached {
            SoundInputs(context: lookup(messageID), storedAppLock: storedAppLock())
        }.value
    }

    /// Plays the incoming cue for `messageID` when every condition above holds.
    func playIncomingSoundIfEligible(messageID: String) async {
        guard let sounds = soundCue.sounds, let parts, isActiveForSound else { return }
        let messages = parts.messages
        let localAci = parts.localAci
        let inputs = await Self.soundInputs(
            messageID: messageID,
            storedAppLock: storedAppLock,
            lookup: { try? messages.incomingSoundContext(messageID: $0, localAci: localAci) }
        )
        // The lookup suspended: the app may have left the foreground meanwhile.
        guard isActiveForSound, inputs.context?.isSoundEligible == true else { return }
        let requiresAuthentication = appLock.map(\.requiresAuthentication) ?? inputs.storedAppLock
        guard requiresAuthentication == false, soundCue.admit(window: Self.incomingSoundWindow) else { return }
        await sounds.playIncoming()
    }
}
