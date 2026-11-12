import MsgrAPI
import MsgrSettingsFeature

/// `DeliveryModel`'s stateless foreground and token-retry helpers (moved out of DeliveryModel.swift, unchanged, for its
/// length limit when MSGR-20.8-IOS added the in-app incoming cue). Nothing here logs.
extension DeliveryModel {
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
