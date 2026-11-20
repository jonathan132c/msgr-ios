import Foundation
import MsgrSettingsFeature

/// An "In-app sounds" setting that can also answer from memory, without touching the database (MSGR-20.5-IOS: the
/// shell's `PrivacyPreferencesCache`). nil while the choice has not been read or saved yet.
protocol InAppSoundsRemembering: InAppSoundsStoring {
    func rememberedInAppSounds() -> Bool?
}

/// MSGR-20.5-IOS: the Privacy screen's "In-app sounds" switch in front of the process's ONE cue player
/// (`MessageSounds.shared`, handed out by `AppEnvironment.makeMessageSounds(setting:)` to both `DeliveryModel` and
/// `LiveConversationMessaging`). Invariants:
/// - The stored choice is checked FIRST, at EVERY cue: off means neither `message_incoming` nor `message_outgoing`
///   plays, and the inner player is never called. The live setting remembers the choice and updates it on every
///   save, so a change applies to the very next cue — no relaunch.
/// - A remembered choice is answered from memory, so no cue (an accepted send, an admitted incoming cue) waits on the
///   shared serial database queue. Only the first read — or one after a failure — is a synchronous database read, so
///   it runs on a detached task, never on the main actor.
/// - An unreadable setting is OFF: the cue stays silent (the quiet direction), never the default.
/// - It wraps a player, never owns one: no second player or audio session exists, and `LocalMessageNotifier`'s
///   `notification.wav` (MSGR-20.7-IOS) never passes through here, so system notifications keep sounding.
/// - It is platform-neutral (pinned by `swift test` on macOS with a fake inner player); nothing here logs and the cue
///   carries no message data.
struct InAppSoundGate: MessageSounding {
    let inner: any MessageSounding
    let isEnabled: @Sendable () async -> Bool

    init(inner: any MessageSounding, isEnabled: @escaping @Sendable () async -> Bool) {
        self.inner = inner
        self.isEnabled = isEnabled
    }

    /// The live gate: `setting` (the shell's `PrivacyPreferencesCache`) is asked at every cue.
    init(inner: any MessageSounding, setting: any InAppSoundsStoring) {
        self.init(inner: inner, isEnabled: { await Self.storedChoice(setting) })
    }

    func playIncoming() async {
        guard await isEnabled() else { return }
        await inner.playIncoming()
    }

    func playOutgoing() async {
        guard await isEnabled() else { return }
        await inner.playOutgoing()
    }

    /// The stored "In-app sounds" choice: from memory when the setting remembers it, else read off the main actor;
    /// false while it cannot be read.
    static func storedChoice(_ setting: any InAppSoundsStoring) async -> Bool {
        let remembering = setting as? any InAppSoundsRemembering
        if let remembered = remembering?.rememberedInAppSounds() {
            return remembered
        }
        return await Task.detached {
            (try? setting.loadInAppSounds()) ?? false
        }.value
    }
}
