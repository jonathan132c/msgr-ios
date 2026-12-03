import Foundation
import MsgrAPI
import MsgrSecurity
import MsgrStorage

/// What the Notification Service Extension runs against (MSGR-4.21-IOS). Production resolves the App Group container,
/// the shared-access-group Keychain and the relay from the extension's Info.plist; tests inject a temporary container,
/// an in-memory Keychain and a stub `URLProtocol` client through the SAME entry point (`NotificationServiceCore`).
public struct NotificationServiceEnvironment: Sendable {
    /// The App Group container root (`.sharedContainerUnavailable` without the entitlement).
    public var containerRoot: @Sendable () throws -> URL
    /// The Keychain holding `dbKey` and the registration (AfterFirstUnlockThisDeviceOnly, the shared access group).
    public var keychain: any KeychainStoring
    /// The relay client for the registered credential; nil when the relay's URL is unusable (the original alert shows).
    public var makeClient: @Sendable (DeviceCredential) -> MsgrClient?
    /// How long the drain may run: well inside the ~30 s iOS gives the extension, leaving room to rewrite.
    public var drainBudget: Duration
    /// How long to wait for the app's envelope in progress before giving up (the original alert shows). This is not
    /// the notification-ownership wait: an in-flight app banner must finish before it can be replaced.
    public var lockTimeout: Duration
    /// Process-wide storage lifecycle, injected so expiry ordering can be proven without UIKit.
    public var suspendDatabase: @Sendable () -> Void
    public var resumeDatabase: @Sendable () -> Void
    /// Called once an expiring run's drain has stopped (after `DeliveryCoordinator.stopDrain` returned), so the
    /// stop → suspend → original order is observable; production does nothing here.
    public var drainStopped: @Sendable () -> Void
    /// MSGR-4.27-IOS: the app's own banners still on screen, which an alert push for an already-bannered message
    /// replaces instead of completing with an empty content (`AppBannerReplacing`). Production reads the notification
    /// center; a test without one sees none.
    public var appBanners: any AppBannerReplacing
    /// Observes the message selected before waiting on notification ownership (nil when none is known). Tests use
    /// this boundary to expire a run while the app's final lookup or notification-center post is still suspended.
    public var announcementSelected: @Sendable (String?) -> Void = { _ in }
    /// MSGR-4.32-IOS: receives, once per completed alert, the input that decided its body. Production writes it to the
    /// extension's log (`NotificationBodyReasonLog.record`); tests capture it. It is handed nothing but the reason.
    public var recordBodyReason: @Sendable (NotificationBodyReason) -> Void

    public init(
        containerRoot: @escaping @Sendable () throws -> URL,
        keychain: any KeychainStoring,
        makeClient: @escaping @Sendable (DeviceCredential) -> MsgrClient?,
        drainBudget: Duration = NotificationServiceEnvironment.defaultDrainBudget,
        lockTimeout: Duration = NotificationServiceEnvironment.defaultLockTimeout,
        suspendDatabase: @escaping @Sendable () -> Void = MsgrDatabase.suspend,
        resumeDatabase: @escaping @Sendable () -> Void = MsgrDatabase.resume,
        drainStopped: @escaping @Sendable () -> Void = {},
        appBanners: any AppBannerReplacing = NoAppBanners(),
        recordBodyReason: @escaping @Sendable (NotificationBodyReason) -> Void = { _ in }
    ) {
        self.recordBodyReason = recordBodyReason
        self.drainStopped = drainStopped
        self.containerRoot = containerRoot
        self.keychain = keychain
        self.makeClient = makeClient
        self.drainBudget = drainBudget
        self.lockTimeout = lockTimeout
        self.suspendDatabase = suspendDatabase
        self.resumeDatabase = resumeDatabase
        self.appBanners = appBanners
    }

    /// The notification center's view of the app's banners wherever UserNotifications exists (pinned by
    /// `AppBannerReplacementTests`, so the production extension can never silently see no banners).
    public static var productionAppBanners: any AppBannerReplacing {
        #if canImport(UserNotifications)
            NotificationCenterAppBanners()
        #else
            NoAppBanners()
        #endif
    }

    /// The drain budget: 20 s of the extension's ~30 s.
    public static let defaultDrainBudget: Duration = .seconds(20)
    /// The lock wait: a few seconds, so an app holding the lock never runs the extension into its expiry.
    public static let defaultLockTimeout: Duration = .seconds(3)

    /// The real extension's environment: the App Group, `MsgrKeychain` in the shared access group, and the relay at the
    /// extension's own `MSGR_BASE_URL` (refused unless https, without the app's fatal error: the original alert shows).
    public static func production(bundle: Bundle = .main) -> NotificationServiceEnvironment {
        let baseURL = try? MsgrBaseURL.validate(bundle.object(forInfoDictionaryKey: MsgrBaseURL.infoPlistKey)).get()
        return NotificationServiceEnvironment(
            containerRoot: { try SharedContainer.url() },
            keychain: MsgrKeychain(accessGroup: MsgrKeychain.sharedAccessGroup),
            makeClient: { credential in baseURL.map { MsgrClient(baseURL: $0, credential: credential) } },
            appBanners: productionAppBanners,
            recordBodyReason: NotificationBodyReasonLog.record
        )
    }
}
