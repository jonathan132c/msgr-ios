import Foundation
import MsgrConversationFeature
import MsgrNotificationService
import MsgrStorage
import SwiftUI
import UserNotifications

#if DEBUG && canImport(UIKit)
    /// DEBUG builds only, and only in a UI-test launch (MSGR-4.21-IOS AC3):
    /// `-msgr-ui-test-notification-tap cold|resume` stores one incoming message (`messageText`, a random local id) in
    /// Mara's seeded conversation and hands the app delegate's system entry point
    /// (`userNotificationCenter(_:didReceive:withCompletionHandler:)`, MSGR-4.25-IOS) a response
    /// (`NotificationResponseFixture`) to the notification the Notification Service Extension would have rewritten for
    /// it — built by the extension's own `MessageNotificationContent`. `cold` delivers it as the app launches (iOS
    /// hands the launching tap to the delegate before the first screen); `resume` on the first return from the
    /// background (a suspended app). The simulator receives no APNs push; a tap on a real system banner is
    /// `UITestNotificationBanner`'s (NotificationTapBannerUITests). Everything from the delegate on — its parsing,
    /// `NotificationRoute`, the app lock, `MainTabView` resolving the id in the encrypted store — is the production
    /// path. A shipped build compiles none of this.
    @MainActor
    enum UITestNotificationTap {
        static let argument = "-msgr-ui-test-notification-tap"
        /// The body of the message the tapped notification names.
        static let messageText = "Tapped notification target"

        /// When the tap is delivered.
        enum Moment: String {
            case cold
            case resume
        }

        private static var delivered = false
        private static var wentToBackground = false

        /// The moment the launch asks for; nil outside a UI-test launch.
        static func moment(arguments: [String] = ProcessInfo.processInfo.arguments) -> Moment? {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: argument),
                  arguments.indices.contains(index + 1)
            else { return nil }
            return Moment(rawValue: arguments[index + 1])
        }

        /// The shell appeared: a `cold` tap arrives now.
        static func launched() {
            guard moment() == .cold else { return }
            deliver()
        }

        /// A `resume` tap arrives on the first return to the foreground after a trip to the background.
        static func scenePhaseChanged(to phase: ScenePhase) {
            guard moment() == .resume else { return }
            switch phase {
            case .background:
                wentToBackground = true
            case .active where wentToBackground:
                deliver()
            default:
                break
            }
        }

        private static func deliver() {
            guard !delivered, let messageID = storeTarget() else { return }
            delivered = true
            let content = UNMutableNotificationContent()
            MessageNotificationContent.apply(
                to: content,
                title: ConversationFixture.title,
                preview: nil,
                messageID: messageID
            )
            // MSGR-4.25-IOS: through the delegate's own system entry point, never past it.
            let center = UNUserNotificationCenter.current()
            guard let response = NotificationResponseFixture.response(userInfo: content.userInfo),
                  let delegate = center.delegate
            else {
                preconditionFailure("the UI-test notification tap could not build a response or find the delegate")
            }
            delegate.userNotificationCenter?(center, didReceive: response, withCompletionHandler: {})
        }

        /// Stores the incoming message the tap names, as the extension's drain would have; nil when it cannot.
        static func storeTarget() -> String? {
            guard let database = try? AppEnvironment.launch.database.database() else { return nil }
            let messageID = UUID().uuidString.lowercased()
            let message = NewMessage(
                id: messageID,
                conversationID: ConversationFixture.conversationID,
                timestamp: Int64(Date().timeIntervalSince1970 * 1000),
                body: messageText,
                direction: .incoming
            )
            guard (try? ConversationStore(database: database).insertMessage(message)) != nil else { return nil }
            return messageID
        }
    }

    /// Feeds the shell's launch and scene phases to `UITestNotificationTap`.
    private struct UITestNotificationTapModifier: ViewModifier {
        @Environment(\.scenePhase) private var scenePhase

        func body(content: Content) -> some View {
            content
                .task { UITestNotificationTap.launched() }
                .onChange(of: scenePhase) { _, phase in UITestNotificationTap.scenePhaseChanged(to: phase) }
        }
    }
#endif

extension View {
    /// DEBUG UI-test launches only: the MSGR-4.21-IOS notification-tap seam (`UITestNotificationTap`); a no-op
    /// everywhere else.
    func uiTestNotificationTap() -> some View {
        #if DEBUG && canImport(UIKit)
            modifier(UITestNotificationTapModifier())
        #else
            self
        #endif
    }
}
