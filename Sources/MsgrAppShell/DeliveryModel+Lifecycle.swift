import MsgrAPI
import MsgrProtocol
import MsgrSettingsFeature

/// `DeliveryModel`'s stateless foreground and token-retry helpers (moved out of DeliveryModel.swift, unchanged, for its
/// length limit when MSGR-20.8-IOS added the in-app incoming cue). Nothing here logs.
extension DeliveryModel {
    /// How long a push wake's drain may run: headroom inside the ~30 s iOS gives a content-available wake.
    static let pushDrainBudget: Duration = .seconds(20)
    /// How many times one token upload is tried before waiting for the next foreground.
    static let pushTokenAttempts = 5

    /// Awaitable completion, including socket.stop; nil parts need no grace because no socket exists.
    func finishBackgroundGrace(sleep: @escaping UploadBackoff.Sleeper) async -> Bool {
        guard let coordinator = parts?.coordinator else { return true }
        return await coordinator.enterBackground(sleep: sleep)
    }

    /// Expiry stops further envelopes without waiting for an outstanding network response.
    func stopBackgroundDelivery() async {
        guard let coordinator = parts?.coordinator else { return }
        await coordinator.stopBackgroundWork()
    }

    /// A wake's expiry must not cancel the scene's independently protected socket grace. MSGR-24.3-IOS: it returns
    /// only once the envelope in hand released its locks (bounded), since the lifecycle suspends right after.
    func stopProtectedPushDrain() async {
        await parts?.coordinator.stopDrainForSuspension()
    }

    /// The first-foreground permission request: only while undetermined, so a decided choice (an upgraded build-8
    /// account's included) is never re-requested.
    nonisolated static func requestIfUndetermined(_ authorizer: any NotificationAuthorizing) async {
        guard await authorizer.status() == .notDetermined else { return }
        _ = await authorizer.requestAlertSound()
    }

    /// One foreground's profile work: owed and stale peer fetches, the own profile's owed upload, discoverability.
    nonisolated static func runProfileLifecycle(_ profiles: ProfileHub.Parts) async {
        await profiles.refresher.refreshPending()
        await profiles.refresher.refreshStale(olderThan: ProfileHub.staleAfter)
        _ = try? await profiles.manager.uploadIfNeeded()
        // MSGR-33.7-IOS: the primary's screenshot flag (a linked device sends nothing). The manager's in-memory memo
        // sends it once per launch and again only when the Block screenshots setting changed.
        _ = try? await profiles.manager.publishFlagsIfNeeded()
        await profiles.discoverability.syncIfNeeded()
    }

    /// Worth retrying: no response, a missing credential, 408, 429 or any 5xx.
    nonisolated static func isTransient(_ error: MsgrAPIError) -> Bool {
        switch error {
        case .transport, .rateLimited: true
        case let .http(status, _): status == 408 || status >= 500
        default: false
        }
    }
}
