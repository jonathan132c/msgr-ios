import MsgrAPI
import MsgrProtocol
import MsgrSettingsFeature

/// MSGR-33.7-IOS: the Privacy screen's `ScreenshotFlagPublishing` over the shared `ProfileHub`.
///
/// A change of Block screenshots re-publishes the account's screenshot flag. The manager re-reads the STORED setting
/// and owns the role (a linked device sends nothing), so this relay holds no device-id logic of its own. Best effort
/// and off the main actor: a failure leaves the in-memory memo unchanged, so the next launch or foreground retries.
struct LiveScreenshotFlagPublisher: ScreenshotFlagPublishing {
    let hub: ProfileHub
    let credential: DeviceCredential

    func publish() {
        let hub = hub
        let credential = credential
        Task.detached(priority: .utility) {
            guard let manager = try? hub.parts(for: credential).manager else { return }
            _ = try? await manager.publishFlagsIfNeeded()
        }
    }
}
