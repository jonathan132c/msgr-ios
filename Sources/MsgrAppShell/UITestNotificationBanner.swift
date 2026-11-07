import Foundation
import MsgrConversationFeature
import MsgrNotificationService
import SwiftUI
import UserNotifications

#if DEBUG && canImport(UIKit)
    /// DEBUG builds only, and only in a UI-test launch (MSGR-4.25-IOS): `-msgr-ui-test-notification-banner
    /// message|inbox` makes the system show a REAL banner the UI test taps on SpringBoard, so the tap reaches the app
    /// delegate exactly as on a phone — through iOS and UIKit, completion handler included.
    /// - At launch it asks for notification permission through the real notification center (the test accepts the
    ///   system prompt) and, for `message`, stores one incoming message (`UITestNotificationTap.messageText`) in Mara's
    ///   seeded conversation.
    /// - On the first trip to the background it posts a notification, one second out: for `message` the content the
    ///   Notification Service Extension's rewrite carries (`MessageNotificationContent`, `userInfo` = the local message
    ///   id only); for `local` the app's own banner, the production `LocalMessageNotifier.content`; for `inbox` the
    ///   relay's generic alert (the `msgr.remote-alert` marker and an `aps` alert, no message id), which a tap parses
    ///   as `.inbox`.
    /// The shell reports progress as a one-point element (`identifier`) whose label is a `State` raw value, so the
    /// test waits on the seam's own signal rather than a sleep. A shipped build compiles none of this.
    @MainActor
    enum UITestNotificationBanner {
        static let argument = "-msgr-ui-test-notification-banner"
        static let identifier = "ui-test-notification-banner"

        /// Which notification the banner shows.
        enum Kind: String {
            /// The Notification Service Extension's rewritten alert (`MessageNotificationContent`).
            case message
            /// The app's OWN banner, posted by the production `LocalMessageNotifier` (a background socket / silent-wake
            /// delivery), naming the stored message.
            case local
            /// The relay's generic alert.
            case inbox
        }

        /// What the seam has done so far (the probe's label).
        enum State: String {
            case waiting
            case armed
            case denied
            case failed
            case scheduled
        }

        /// The kind the launch asks for; nil outside a UI-test launch.
        static func kind(arguments: [String] = ProcessInfo.processInfo.arguments) -> Kind? {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: argument),
                  arguments.indices.contains(index + 1)
            else { return nil }
            return Kind(rawValue: arguments[index + 1])
        }

        /// Asks for permission and stores the target message; the state the probe then shows.
        static func arm(_ kind: Kind) async -> (State, String?) {
            var messageID: String?
            if kind != .inbox {
                guard let stored = UITestNotificationTap.storeTarget() else { return (.failed, nil) }
                messageID = stored
            }
            let center = UNUserNotificationCenter.current()
            let granted = await (try? center.requestAuthorization(options: [.alert, .sound])) ?? false
            return (granted ? .armed : .denied, messageID)
        }

        /// Posts the notification (the app is already in the background), every kind scheduled one second out.
        /// `local` carries the production `LocalMessageNotifier.content` — the exact banner a background delivery
        /// posts — but not its immediate (`trigger: nil`) delivery: posted at the very scene-phase change that
        /// backgrounds the app, an immediate request raced the home transition and was not shown as a banner
        /// (NotificationTapBannerUITests' "no banner appeared"), while the one-second kinds were — a moment a real
        /// background delivery never hits.
        static func post(_ kind: Kind, messageID: String?) async -> State {
            var content = UNMutableNotificationContent()
            switch kind {
            case .local:
                guard let messageID else { return .failed }
                content = LocalMessageNotifier.content(
                    title: ConversationFixture.title,
                    preview: nil,
                    messageID: messageID,
                    silent: false
                )
            case .message:
                guard let messageID else { return .failed }
                MessageNotificationContent.apply(
                    to: content,
                    title: ConversationFixture.title,
                    preview: nil,
                    messageID: messageID
                )
            case .inbox:
                content.title = "msgr"
                content.body = NotificationPayload.genericBody
                content.userInfo = [
                    NotificationPayload.remoteAlertMarker: true,
                    "aps": ["alert": ["title": "msgr", "body": NotificationPayload.genericBody]],
                ]
            }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)
            UNUserNotificationCenter.current().add(request) { _ in }
            return .scheduled
        }
    }

    /// Drives `UITestNotificationBanner` from the shell's launch and scene phases and shows its probe.
    private struct UITestNotificationBannerModifier: ViewModifier {
        let kind: UITestNotificationBanner.Kind
        @Environment(\.scenePhase) private var scenePhase
        @State private var state = UITestNotificationBanner.State.waiting
        @State private var messageID: String?

        func body(content: Content) -> some View {
            content
                .task {
                    let (armed, stored) = await UITestNotificationBanner.arm(kind)
                    messageID = stored
                    state = armed
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .background, state == .armed else { return }
                    state = .scheduled
                    let stored = messageID
                    Task { state = await UITestNotificationBanner.post(kind, messageID: stored) }
                }
                .overlay(alignment: .topLeading) {
                    Text(state.rawValue)
                        .font(.system(size: 1))
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .allowsHitTesting(false)
                        .accessibilityLabel(state.rawValue)
                        .accessibilityIdentifier(UITestNotificationBanner.identifier)
                }
        }
    }
#endif

extension View {
    /// DEBUG UI-test launches only: the MSGR-4.25-IOS system-banner seam (`UITestNotificationBanner`); a no-op
    /// everywhere else.
    @ViewBuilder
    func uiTestNotificationBanner() -> some View {
        #if DEBUG && canImport(UIKit)
            if let kind = UITestNotificationBanner.kind() {
                modifier(UITestNotificationBannerModifier(kind: kind))
            } else {
                self
            }
        #else
            self
        #endif
    }
}
