import Foundation

/// Every decision of the PushKit delegate (MSGR-8.5-IOS), in plain Swift so `swift test` drives it: the iOS-only
/// `VoIPPushCoordinator` only translates `PKPushRegistryDelegate` callbacks into these two calls.
///
/// - A VoIP token goes to the process's `DeliveryModel` (`registerVoIPPushToken`: `PUT /accounts/push`, `apns-voip`).
/// - An incoming VoIP push is reported to the system BEFORE `completion` runs: through the slot's bridge
///   (`CallKitBridge.receiveVoIPPush`, which then pulls the offer), or — when no bridge can be built (no reporter, no
///   readable credential) — as a placeholder ended at once (`CallSystemReporting.reportUnavailable`). The payload is
///   never read. Any other push type is only completed.
@MainActor
struct VoIPPushRouter {
    private let slot: CallKitBridgeSlot
    private let reporter: any CallSystemReporting
    private let delivery: @MainActor () -> DeliveryModel?
    private let lifecycle: BackgroundDatabaseLifecycle?

    init(
        slot: CallKitBridgeSlot,
        reporter: any CallSystemReporting,
        delivery: @escaping @MainActor () -> DeliveryModel? = { DeliveryHub.resolve() },
        lifecycle: BackgroundDatabaseLifecycle? = nil
    ) {
        self.slot = slot
        self.reporter = reporter
        self.delivery = delivery
        self.lifecycle = lifecycle
    }

    /// `pushRegistry(_:didUpdate:for:)`.
    func tokenUpdated(_ token: Data, isVoIP: Bool) {
        guard isVoIP else { return }
        delivery()?.registerVoIPPushToken(token)
    }

    /// `pushRegistry(_:didReceiveIncomingPushWith:for:completion:)`.
    func incomingPush(isVoIP: Bool, completion: () -> Void) {
        defer { completion() }
        guard isVoIP else { return }
        let lease = lifecycle?.beginWake(stop: { [delivery] in await delivery()?.stopProtectedPushDrain() })
        if lifecycle != nil, lease == nil {
            reporter.reportUnavailable()
            return
        }
        if let bridge = slot.resolve() {
            bridge.receiveVoIPPush()
            if let lifecycle, let lease {
                Task {
                    await bridge.settle()
                    lifecycle.finish(lease)
                }
            }
        } else {
            reporter.reportUnavailable()
            if let lifecycle, let lease {
                lifecycle.finish(lease)
            }
        }
    }
}
