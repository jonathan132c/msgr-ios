import Foundation
#if os(iOS)
    import AVFoundation
#endif

/// The in-app message cues (MSGR-20.8-IOS): the seam `DeliveryModel` plays its incoming cue through, and
/// `LiveConversationMessaging` an accepted send's outgoing cue (MSGR-20.2-IOS). The live one is
/// `MessageSounds` (iOS only); macOS builds and tests get none or a fake. No default implementations, so every player
/// decides both cues. Implementations receive nothing about the message — no text, guid or sender — and never log.
protocol MessageSounding: Sendable {
    /// An eligible message arrived while the app is active.
    func playIncoming() async
    /// A composer send this device made was accepted (MSGR-20.2-IOS: called once by `LiveConversationMessaging` after
    /// `sendText` / `sendAttachment` returned; never for a refused send, an edit or a receipt).
    func playOutgoing() async
}

/// The two in-app cue files, bundled at Msgr.app's root by MSGR-20.7-IOS (App/Sounds/, pinned by BundledSoundTests).
enum MessageSoundFile {
    static let incoming = (name: "message_incoming", type: "mp3")
    static let outgoing = (name: "message_outgoing", type: "wav")
}

#if os(iOS)
    /// The sole owner of the shared in-app audio component (MSGR-20.8-IOS). Invariants:
    /// - Two `AVAudioPlayer`s, for `message_incoming.mp3` and `message_outgoing.wav`, are loaded and prepared once, so
    ///   a cue starts without decoding; a file missing from the bundle leaves that cue silent, never a crash.
    /// - MSGR-4.28-IOS: they are prepared only under `.ambient`, confirmed first through `MessageCuePlayers` — at init
    ///   (the launch path builds `shared`), or at the first play when a capture category held the session then.
    ///   Preparing under the default `.soloAmbient` took the session and paused other apps' music on launch.
    /// - Every cue plays under the `.ambient` category, confirmed (and re-set) at EACH play through
    ///   `MessageCueSession`, because voice messages, the recorder and calls change the shared session and never put
    ///   it back: the ring/silent switch mutes the cues and other apps' audio is mixed with, never interrupted. A cue
    ///   whose session cannot be put in `.ambient` stays silent. The session is never activated or deactivated here
    ///   (never `.notifyOthersOnDeactivation`) — the cues never take audio focus to give back.
    /// - Nothing here logs; a cue carries no message data.
    @MainActor
    final class MessageSounds: MessageSounding {
        /// The process's one player (MSGR-20.2-IOS), shared by the incoming and the outgoing cue
        /// (`AppEnvironment.makeMessageSounds(setting:)`, behind MSGR-20.5-IOS's `InAppSoundGate`); built on first use,
        /// on the main actor.
        static let shared = MessageSounds()

        private let players: MessageCuePlayers<AVAudioPlayer>
        private let session: MessageCueSession

        init(bundle: Bundle = .main, session: MessageCueSession = .shared) {
            self.session = session
            players = MessageCuePlayers(session: session) { cue in
                Self.preload(cue == .incoming ? MessageSoundFile.incoming : MessageSoundFile.outgoing, from: bundle)
            }
        }

        func playIncoming() {
            play(players.player(for: .incoming))
        }

        func playOutgoing() {
            play(players.player(for: .outgoing))
        }

        private func play(_ player: AVAudioPlayer?) {
            session.play(player.map { player in
                {
                    player.currentTime = 0
                    player.play()
                }
            })
        }

        private static func preload(_ file: (name: String, type: String), from bundle: Bundle) -> AVAudioPlayer? {
            guard let url = bundle.url(forResource: file.name, withExtension: file.type),
                  let player = try? AVAudioPlayer(contentsOf: url)
            else { return nil }
            player.prepareToPlay()
            return player
        }
    }
#endif
