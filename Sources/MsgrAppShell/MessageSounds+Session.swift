import Foundation
#if os(iOS)
    import AVFoundation
#endif

/// The audio-session step every in-app cue takes IMMEDIATELY before it starts (MSGR-20.8-IOS). The shared
/// `AVAudioSession` is also set by voice-message playback (`.playAndRecord`), the voice recorder (`.record`) and calls
/// (`.playAndRecord`), none of which put the category back, so `.ambient` set once at init would not hold: a later cue
/// would play under a non-mixable category the ring/silent switch does not mute. So the category is confirmed — and
/// re-set when it is not `.ambient` — at every play, and a cue whose session cannot be put in `.ambient` stays silent:
/// it never plays under any other category. A session held by a capture category (`.playAndRecord`: a call or voice
/// playback; `.record`: the recorder) is never switched: `.ambient` has no audio input, so the switch would drop the
/// microphone mid-call or cut a recording off — the cue stays silent instead. Platform-free so `swift test` drives it
/// with a fake session; the live one (`MessageCueSession.shared`) is iOS only. Nothing here logs.
@MainActor
struct MessageCueSession {
    /// Whether the shared session's category takes audio input right now (`.playAndRecord` or `.record`).
    let isCapturing: () -> Bool
    /// Whether the shared session's category is `.ambient` right now.
    let isAmbient: () -> Bool
    /// Sets the shared session's category to `.ambient`; false when the session refused.
    let setAmbient: () -> Bool

    /// Confirms `.ambient`, re-setting it when another component changed the category — unless a capture category
    /// holds the session, which is left untouched (false). True only when the session reads `.ambient` afterwards.
    func prepare() -> Bool {
        guard !isCapturing() else { return false }
        return isAmbient() || (setAmbient() && isAmbient())
    }

    /// Starts one cue: `start` runs only after `prepare()` confirmed `.ambient`; a nil `start` (a cue whose file was
    /// missing) touches nothing.
    func play(_ start: (() -> Void)?) {
        guard let start, prepare() else { return }
        start()
    }
}

#if os(iOS)
    extension MessageCueSession {
        /// The live shared `AVAudioSession`. `.ambient` mixes with other apps' audio and honours the ring/silent
        /// switch; the session is never deactivated here, so nothing is ever handed back with
        /// `.notifyOthersOnDeactivation`.
        static var shared: MessageCueSession {
            MessageCueSession(
                isCapturing: {
                    let category = AVAudioSession.sharedInstance().category
                    return category == .playAndRecord || category == .record
                },
                isAmbient: { AVAudioSession.sharedInstance().category == .ambient },
                setAmbient: { (try? AVAudioSession.sharedInstance().setCategory(.ambient)) != nil }
            )
        }
    }
#endif
