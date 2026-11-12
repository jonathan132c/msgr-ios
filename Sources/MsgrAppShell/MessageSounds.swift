import Foundation
#if os(iOS)
    import AVFoundation
#endif

/// The in-app message cues (MSGR-20.8-IOS): the seam `DeliveryModel` plays its incoming cue through. The live one is
/// `MessageSounds` (iOS only); macOS builds and tests get none or a fake. No default implementations, so every player
/// decides both cues. Implementations receive nothing about the message — no text, guid or sender — and never log.
protocol MessageSounding: Sendable {
    /// An eligible message arrived while the app is active.
    func playIncoming() async
    /// A message this device sent was accepted. Its caller is the accepted-send piece (MSGR-20.9); nothing in this
    /// piece calls it.
    func playOutgoing() async
}

/// The two in-app cue files, bundled at Msgr.app's root by MSGR-20.7-IOS (App/Sounds/, pinned by BundledSoundTests).
enum MessageSoundFile {
    static let incoming = (name: "message_incoming", type: "mp3")
    static let outgoing = (name: "message_outgoing", type: "wav")
}

#if os(iOS)
    /// The sole owner of the shared in-app audio component (MSGR-20.8-IOS). Invariants:
    /// - Two `AVAudioPlayer`s, for `message_incoming.mp3` and `message_outgoing.wav`, are loaded and prepared once at
    ///   init, so a cue starts without decoding; a file missing from the bundle leaves that cue silent, never a crash.
    /// - Every cue plays under the `.ambient` category, confirmed (and re-set) at EACH play through
    ///   `MessageCueSession`, because voice messages, the recorder and calls change the shared session and never put
    ///   it back: the ring/silent switch mutes the cues and other apps' audio is mixed with, never interrupted. A cue
    ///   whose session cannot be put in `.ambient` stays silent. The session is never deactivated with
    ///   `.notifyOthersOnDeactivation` — the cues never take audio focus to give back.
    /// - Nothing here logs; a cue carries no message data.
    @MainActor
    final class MessageSounds: MessageSounding {
        private let incoming: AVAudioPlayer?
        private let outgoing: AVAudioPlayer?
        private let session: MessageCueSession

        init(bundle: Bundle = .main, session: MessageCueSession = .shared) {
            self.session = session
            incoming = Self.preload(MessageSoundFile.incoming, from: bundle)
            outgoing = Self.preload(MessageSoundFile.outgoing, from: bundle)
        }

        func playIncoming() {
            play(incoming)
        }

        func playOutgoing() {
            play(outgoing)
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
