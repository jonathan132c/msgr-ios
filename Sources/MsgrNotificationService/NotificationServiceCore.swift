#if canImport(UserNotifications)
    import Foundation
    import UserNotifications

    /// The Notification Service Extension's production entry point (MSGR-4.21-IOS). The extension target's principal
    /// class is a thin subclass of this one (NotificationServiceExtension/NotificationService.swift); everything it
    /// does lives here, in the package, so `swift test` drives the real `didReceive(_:withContentHandler:)`.
    ///
    /// Invariants:
    /// - A push without the relay's alert marker (`NotificationPayload.isRemoteAlert`) is handed back untouched.
    /// - The relay's alert is rewritten from what `ExtensionDelivery` stored: the conversation's title, the decrypted
    ///   text only when the shared preview gate allows it (else "New message"), `threadIdentifier` = the title, and
    ///   `userInfo` = the local message id ONLY (the tap opens that conversation through `NotificationRoute`), whether
    ///   or not the text is shown. The original's badge is kept; its sound becomes the supplied `notification.wav`
    ///   (`MessageNotificationSound`, MSGR-20.7-IOS), named so iOS resolves it from the main app bundle.
    /// - Any failure (`ExtensionOutcome.failed`), and `serviceExtensionTimeWillExpire`, hand back the ORIGINAL content
    ///   unchanged (the generic alert, whose tap opens Chats), so no message is ever left without a notification.
    /// - MSGR-4.24-IOS: a drain that completed with nothing new (`ExtensionOutcome.nothingNew` — the app's
    ///   content-available wake stored these envelopes first and posts its own banner for them) completes SILENTLY: an
    ///   empty content with no alert, no sound and no `userInfo`, so iOS displays nothing for this push and one message
    ///   never shows two notifications.
    /// - The content handler is called exactly once.
    /// - Nothing here logs (SwiftLint `no_logging_in_notification_service`).
    open class NotificationServiceCore: UNNotificationServiceExtension, @unchecked Sendable {
        private let environment: NotificationServiceEnvironment
        private let pending = PendingNotification()

        /// The real extension: the production environment (App Group, shared Keychain, the bundle's relay URL).
        override public init() {
            environment = .production()
            super.init()
        }

        /// The same entry point over an injected environment (tests).
        public init(environment: NotificationServiceEnvironment) {
            self.environment = environment
            super.init()
        }

        override open func didReceive(
            _ request: UNNotificationRequest,
            withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
        ) {
            let original = request.content
            let delivery = OneShotDelivery(original: original, handler: contentHandler)
            guard NotificationPayload.isRemoteAlert(original.userInfo) else {
                delivery.deliverOriginal()
                return
            }
            let run = ExtensionDelivery(environment: environment)
            pending.begin(delivery: delivery, run: run)
            let task = Task {
                switch await run.run() {
                case let .rewrite(rewrite):
                    delivery.deliver(rewrite)
                case .nothingNew:
                    delivery.deliverSilent()
                case .failed:
                    delivery.deliverOriginal()
                }
            }
            pending.track(task)
        }

        override open func serviceExtensionTimeWillExpire() {
            // Reserve atomically BEFORE scheduling: a late rewrite/silent result cannot overtake expiry.
            let (reserved, run) = pending.takeOriginal()
            guard let original = reserved else { return }
            let suspend = environment.suspendDatabase
            Task {
                await run?.stop()
                suspend()
                original.deliverOriginal()
            }
        }

        /// Terminal signal for package tests, including a drain released after expiry already delivered its alert.
        func waitForDelivery() async {
            await pending.task?.value
        }
    }

    /// The request in flight, for `serviceExtensionTimeWillExpire`.
    private final class PendingNotification: @unchecked Sendable {
        private let lock = NSLock()
        private var delivery: OneShotDelivery?
        private var run: ExtensionDelivery?
        private var running: Task<Void, Never>?

        var task: Task<Void, Never>? {
            lock.withLock { running }
        }

        func track(_ task: Task<Void, Never>) {
            lock.withLock { running = task }
        }

        func begin(delivery: OneShotDelivery, run: ExtensionDelivery) {
            lock.withLock {
                self.delivery = delivery
                self.run = run
            }
        }

        func takeOriginal() -> (OneShotDelivery?, ExtensionDelivery?) {
            lock.withLock {
                defer {
                    delivery = nil
                    run = nil
                }
                return (delivery?.reserveOriginal(), run)
            }
        }
    }

    /// Calls the content handler exactly once: with the rewrite, with nothing to show, or with the original content
    /// unchanged. Only the rewrite names `MessageNotificationSound`; the original and the silent content never do.
    private final class OneShotDelivery: @unchecked Sendable {
        private let lock = NSLock()
        private let original: UNNotificationContent
        private var handler: ((UNNotificationContent) -> Void)?

        init(original: UNNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
            self.original = original
            self.handler = handler
        }

        func deliverOriginal() {
            take()?(original)
        }

        /// Removes the handler from competing completions while retaining it for ordered expiry delivery.
        func reserveOriginal() -> OneShotDelivery? {
            guard let reserved = take() else { return nil }
            return OneShotDelivery(original: original, handler: reserved)
        }

        /// MSGR-4.24-IOS: an empty content — no title, body, sound, badge or `userInfo` — which iOS does not display.
        /// Only for a drain that completed with nothing new; never on a failure.
        func deliverSilent() {
            take()?(UNMutableNotificationContent())
        }

        func deliver(_ rewrite: NotificationRewrite) {
            guard let content = original.mutableCopy() as? UNMutableNotificationContent else {
                deliverOriginal()
                return
            }
            MessageNotificationContent.apply(
                to: content,
                title: rewrite.title,
                preview: rewrite.preview,
                messageID: rewrite.messageID
            )
            content.sound = MessageNotificationSound.sound
            take()?(content)
        }

        private func take() -> ((UNNotificationContent) -> Void)? {
            lock.withLock {
                defer { handler = nil }
                return handler
            }
        }
    }
#endif
