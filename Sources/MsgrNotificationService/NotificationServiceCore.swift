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
    ///   Failure and expiry revoke the app's pending post and withdraw its known request without center callbacks.
    ///   Before drain selection, cleanup discovers arrivals since the pre-drain checkpoint (including a banner the
    ///   app posted during GET); a pre-existing banner cannot identify an unfetched alert's message.
    /// - MSGR-4.24-IOS: a drain that completed with nothing new and no stored message left to announce
    ///   (`ExtensionOutcome.nothingNew`: a receipts / typing push, or every message already notified) hands back an
    ///   empty content with no alert, no sound and no `userInfo`. MSGR-4.27-IOS: a message the app's wake stored first
    ///   is NOT this case — it is rewritten like the extension's own, since the app no longer banners an alert push and
    ///   an empty content is not reliably suppressed without the Notification Filtering entitlement. Nor is a message
    ///   the app already BANNERED (socket / silent wake): its banner still on screen is removed and the push shows the
    ///   same message's rewrite in its place, without a second sound (`ExtensionOutcome.replaceAppBanner`).
    /// - The content handler is called exactly once.
    /// - MSGR-4.32-IOS: every completed msgr alert (rewrite, empty content, original on failure or expiry) hands
    ///   exactly one `NotificationBodyReason` to `environment.recordBodyReason`, before the content handler runs.
    /// - Nothing here logs (SwiftLint `no_logging_in_notification_service`); the reason's one log line is written by
    ///   `NotificationBodyReasonLog`, the module's only logging file.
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
            let record = environment.recordBodyReason
            pending.begin(delivery: delivery, run: run)
            let task = Task {
                switch await run.run() {
                case let .rewrite(rewrite):
                    delivery.deliver(rewrite) { record(rewrite.reason) }
                case let .replaceAppBanner(rewrite):
                    delivery.deliver(rewrite, sounding: false) { record(rewrite.reason) }
                case .nothingNew:
                    delivery.deliverSilent { record(NotificationBodyReason(.nothingNew)) }
                case .failed:
                    delivery.deliverOriginal {
                        await run.stopBeforeOriginalAlert()
                        await record(run.failureReason())
                    }
                }
            }
            pending.track(task)
        }

        override open func serviceExtensionTimeWillExpire() {
            // Reserve atomically BEFORE scheduling: a late rewrite/silent result cannot overtake expiry.
            let (reserved, run) = pending.takeOriginal()
            guard let original = reserved else { return }
            let suspend = environment.suspendDatabase
            let record = environment.recordBodyReason
            Task {
                // MSGR-4.27-IOS: stop the drain (MSGR-24.1-IOS's stop → suspend → original order) and withdraw the
                // app's pending banner for this push before the original alert shows.
                await run?.stopBeforeOriginalAlert()
                suspend()
                record(NotificationBodyReason(.drainExpired))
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

        /// Claim the handler synchronously so expiry cannot deliver while a failed run withdraws known requests.
        func deliverOriginal(after cleanup: @escaping @Sendable () async -> Void) {
            guard let claimed = reserveOriginal() else { return }
            Task {
                await cleanup()
                claimed.deliverOriginal()
            }
        }

        /// MSGR-4.24-IOS: an empty content — no title, body, sound, badge or `userInfo`. Only for a drain that
        /// completed with nothing to announce; never on a failure.
        /// `claimed` (MSGR-4.32-IOS: the body reason's record) runs only if this call wins the handler, before it.
        func deliverSilent(claimed: () -> Void = {}) {
            guard let handler = take() else { return }
            claimed()
            handler(UNMutableNotificationContent())
        }

        /// `sounding: false` (MSGR-4.27-IOS, `.replaceAppBanner`): the rewrite takes the place of the app's banner,
        /// which already played the message's one sound. `claimed` as for `deliverSilent`.
        func deliver(_ rewrite: NotificationRewrite, sounding: Bool = true, claimed: () -> Void = {}) {
            guard let content = original.mutableCopy() as? UNMutableNotificationContent else {
                deliverOriginal()
                return
            }
            if rewrite.isLocked {
                // MSGR-33.10-IOS: a locked chat's message shows no title, no sender and no text.
                MessageNotificationContent.applyLocked(to: content, messageID: rewrite.messageID)
            } else {
                MessageNotificationContent.apply(
                    to: content,
                    title: rewrite.title,
                    preview: rewrite.preview,
                    messageID: rewrite.messageID
                )
            }
            content.sound = sounding ? MessageNotificationSound.sound : nil
            guard let handler = take() else { return }
            claimed()
            handler(content)
        }

        private func take() -> ((UNNotificationContent) -> Void)? {
            lock.withLock {
                defer { handler = nil }
                return handler
            }
        }
    }
#endif
