/// The delegate's UIKit-free push path, including resolution before any scene exists.
@MainActor
enum PushDatabaseDelivery {
    private final class Wake {
        var delivery: DeliveryModel?
        var expired = false
    }

    enum Result: Equatable, Sendable {
        case newData, noData, failed
    }

    static func drain(
        lifecycle: BackgroundDatabaseLifecycle,
        presentedRemotely: Bool,
        resolve: @MainActor () -> DeliveryModel? = DeliveryHub.resolve
    ) async -> Result {
        let wake = Wake()
        guard let lease = lifecycle.beginWake(stop: {
            wake.expired = true
            await wake.delivery?.stopProtectedPushDrain()
        }) else {
            return .failed
        }
        defer { lifecycle.finish(lease) }
        wake.delivery = resolve()
        guard let delivery = wake.delivery else { return .noData }
        do {
            let stored = try await delivery.handlePush(presentedRemotely: presentedRemotely)
            if wake.expired {
                return .failed
            }
            return stored ? .newData : .noData
        } catch {
            return .failed
        }
    }
}
