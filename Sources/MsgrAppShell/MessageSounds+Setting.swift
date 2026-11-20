import Foundation
import MsgrSettingsFeature

/// MSGR-20.5-IOS: the Privacy screen's "In-app sounds" switch in front of the process's ONE cue player
/// (`MessageSounds.shared`, handed out by `AppEnvironment.makeMessageSounds(setting:)` to both `DeliveryModel` and
/// `LiveConversationMessaging`). Invariants:
/// - The stored choice is checked FIRST, at EVERY cue: off means neither `message_incoming` nor `message_outgoing`
///   plays, and the inner player is never called. Nothing is cached, so a change applies to the very next cue —
///   no relaunch.
/// - The read is a synchronous database read, so it runs on a detached task, never on the main actor; the caller
///   already starts the incoming cue without awaiting it, so the read can never hold a delivery ack.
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

    /// The live gate: `setting` (the shell's `PrivacyPreferencesCache`) is read at every cue.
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

    /// The stored "In-app sounds" choice, read off the main actor; false while it cannot be read.
    static func storedChoice(_ setting: any InAppSoundsStoring) async -> Bool {
        await Task.detached {
            (try? setting.loadInAppSounds()) ?? false
        }.value
    }
}
