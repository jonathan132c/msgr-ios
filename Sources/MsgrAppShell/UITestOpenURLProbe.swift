#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import SwiftUI

    /// DEBUG builds only, and only in a UI-test launch: stands in for the system browser hand-off (MSGR-5.11-IOS), so a
    /// UI test can see exactly which URL a tapped message link handed over. The conversation's own open handler
    /// (`MessageLinkOpening`, which refuses anything but http(s)) still runs first and forwards here; a shipped build
    /// compiles none of this and opens Safari. The UI-test runner is a separate process, so on the
    /// `-msgr-ui-test-chats conversation-links` launch the shell reports the last URL as a one-point, non-interactive
    /// element whose label is that URL's `absoluteString` (`none` before any hand-off), re-read four times a second.
    /// Every UI-test launch records instead of opening Safari, so no test ever leaves the app.
    enum UITestOpenURLProbe {
        static let identifier = "ui-test-opened-url"
        /// The probe's label before any URL was handed off.
        static let nothingOpened = "none"

        private static let lock = NSLock()
        private nonisolated(unsafe) static var opened: URL?

        /// Records the URL the app would have opened in the browser.
        static func record(_ url: URL) {
            lock.withLock { opened = url }
        }

        /// The last URL handed off, if any.
        static var lastOpened: URL? {
            lock.withLock { opened }
        }

        /// In a UI-test launch, makes `MessageLinkOpening` hand allowed message links here instead of the browser.
        @MainActor static func installIfUITestLaunch() {
            guard UITestLaunchMode.isActive() else { return }
            MessageLinkOpening.uiTestRecorder = { record($0) }
        }
    }

    /// The probe element itself.
    struct UITestOpenURLProbeView: View {
        var body: some View {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let label = UITestOpenURLProbe.lastOpened?.absoluteString ?? UITestOpenURLProbe.nothingOpened
                Text(label)
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityLabel(label)
                    .accessibilityIdentifier(UITestOpenURLProbe.identifier)
            }
        }
    }
#endif
