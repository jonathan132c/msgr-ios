#if os(iOS)
    import Foundation
    @preconcurrency import PushKit

    /// PushKit behind the CallKit bridge (MSGR-8.5-IOS, iOS only): it only translates `PKPushRegistryDelegate`
    /// callbacks into `VoIPPushRouter` (plain Swift, `swift test`-covered) — the VoIP token to `PUT /accounts/push`
    /// (`platform: "apns-voip"`), and every incoming VoIP push — content-free: the payload is never read — reported to
    /// CallKit INSIDE this delegate call before `completion` runs. The registry is injected (the main-queue
    /// `PKPushRegistry` in production). The token is never logged.
    @MainActor
    final class VoIPPushCoordinator: NSObject {
        private let registry: PKPushRegistry
        private let router: VoIPPushRouter

        init(router: VoIPPushRouter, registry: PKPushRegistry = PKPushRegistry(queue: .main)) {
            self.router = router
            self.registry = registry
            super.init()
            registry.delegate = self
            registry.desiredPushTypes = [.voIP]
        }
    }

    extension VoIPPushCoordinator: @preconcurrency PKPushRegistryDelegate {
        func pushRegistry(_: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
            router.tokenUpdated(pushCredentials.token, isVoIP: type == .voIP)
        }

        func pushRegistry(_: PKPushRegistry, didInvalidatePushTokenFor _: PKPushType) {
            // The server keeps the stale token until the next registration replaces it; pushes to it simply fail.
        }

        func pushRegistry(
            _: PKPushRegistry,
            didReceiveIncomingPushWith _: PKPushPayload,
            for type: PKPushType,
            completion: @escaping () -> Void
        ) {
            router.incomingPush(isVoIP: type == .voIP, completion: completion)
        }
    }
#endif
