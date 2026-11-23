#if DEBUG && os(iOS)
    import AVFoundation
    import SwiftUI

    /// DEBUG UI-test launches with `-msgr-ui-test-audio-probe` only (MSGR-4.28-IOS): labels the app process's LIVE
    /// shared `AVAudioSession` category (`ui-test-audio-category`, its raw value, polled like `UITestCallProbeView`),
    /// which a UI test cannot read from its own process, so LaunchAudioSessionUITests can see what a real launch,
    /// background and foreground left there. Reads only; invisible; never in Release.
    struct UITestAudioSessionProbeView: View {
        static let argument = "-msgr-ui-test-audio-probe"
        static let identifier = "ui-test-audio-category"

        static var isRequested: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains(argument)
        }

        var body: some View {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let category = AVAudioSession.sharedInstance().category.rawValue
                Text(category)
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityLabel(category)
                    .accessibilityIdentifier(Self.identifier)
            }
        }
    }
#endif
