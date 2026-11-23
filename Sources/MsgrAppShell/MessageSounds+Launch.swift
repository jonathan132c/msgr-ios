#if os(iOS)
    import Foundation
    import UIKit

    /// MSGR-4.28-IOS: launching or foregrounding msgr leaves another app's music or video playing. The process starts
    /// in the non-mixable `.soloAmbient` category, so anything that takes the session while it holds that category —
    /// the cue preload, or any later launch-path code — pauses the other app. So the delegate confirms the mixable
    /// `.ambient` (`MessageCueSession.prepare()`) at launch and again on every `willEnterForeground`, before any
    /// screen shows. Like every cue, a capture category (`.playAndRecord` / `.record`: a call, voice playback or the
    /// recorder still running) is never switched, and the session is never activated or deactivated here: only a
    /// feature the user starts takes exclusive audio. Pinned by LaunchAudioSessionTests (the installed foreground
    /// observer, app-hosted) and LaunchAudioSessionUITests (a real launch, background and foreground). Nothing logs.
    @MainActor
    enum LaunchAudioSession {
        private static var foregroundObserver: (any NSObjectProtocol)?

        /// Confirms `.ambient` now and observes every foregrounding; a second call only re-confirms.
        static func install(center: NotificationCenter = .default) {
            _ = MessageCueSession.shared.prepare()
            guard foregroundObserver == nil else { return }
            foregroundObserver = center.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    _ = MessageCueSession.shared.prepare()
                }
            }
        }
    }
#endif
