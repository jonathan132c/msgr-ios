import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrStorage

@MainActor
extension AppEnvironment {
    /// The CallKit bridge for `credential` (MSGR-8.5-IOS): the SAME coordinator the call screen and live delivery use
    /// (`callStack`), callers named from the local conversation title only, and a VoIP push's pull through the
    /// process's one `DeliveryModel` (`handlePush`, the MSGR-4.7-IOS pull path).
    func makeCallKitBridge(credential: DeviceCredential, reporter: any CallSystemReporting) -> CallKitBridge {
        Self.callKitBridge(
            stack: callStack(credential: credential), reporter: reporter, lifecycle: DeliveryHub.lifecycle
        )
    }

    /// The bridge's composition over `stack` (what `makeCallKitBridge` builds; `swift test` drives it over a fixture
    /// stack). `delivery` is where the push's pull finds the process's `DeliveryModel` (`DeliveryHub`).
    static func callKitBridge(
        stack: CallStack,
        reporter: any CallSystemReporting,
        delivery: @escaping @MainActor () -> DeliveryModel? = { DeliveryHub.resolve() },
        lifecycle: BackgroundDatabaseLifecycle? = nil
    ) -> CallKitBridge {
        let signaling = stack.signaling
        return CallKitBridge(
            coordinator: stack.coordinator,
            reporter: reporter,
            describePeer: { aci in signaling.describe(aci: aci) },
            pull: voipPull(delivery: delivery),
            audio: { CallMedia.audio },
            lifecycle: lifecycle
        )
    }

    /// A VoIP push's pull: the process's `DeliveryModel.handlePush`; without one (no readable credential) the pull
    /// fails as `.storage`, so the bridge ends its placeholder as failed.
    static func voipPull(
        delivery: @escaping @MainActor () -> DeliveryModel?
    ) -> @MainActor () async throws -> Void {
        {
            guard let model = delivery() else { throw DeliveryFailure.storage }
            _ = try await model.handlePush()
        }
    }
}

/// The process's one CallKit bridge (MSGR-8.5-IOS), reachable from the PushKit / CallKit adapters as well as the shell:
/// a VoIP push can launch the app in the background before any scene exists. Nil until the iOS adapter installed its
/// reporter (never under `swift test`), in a DEBUG UI-test launch (no CallKit, no network), and while no credential
/// is readable.
@MainActor
enum CallKitHub {
    /// The production slot: the launch environment's credential and call stack.
    static let slot = CallKitBridgeSlot(
        launchState: { AppEnvironment.launch.launchState() },
        make: { credential, reporter in
            AppEnvironment.launch.makeCallKitBridge(credential: credential, reporter: reporter)
        }
    )

    /// The system call UI, installed once by `CallKitSystem.install()` (iOS only).
    static var reporter: (any CallSystemReporting)? {
        get { slot.reporter }
        set { slot.reporter = newValue }
    }

    /// The bridge over the process's current call coordinator (`CallKitBridgeSlot.resolve`).
    static func resolve() -> CallKitBridge? {
        slot.resolve()
    }
}

/// Holds the one CallKit bridge (MSGR-8.5-IOS) — plain Swift, so its gates run under `swift test`: no reporter, a
/// DEBUG UI-test launch or a launch state other than `.registered` builds nothing; a bridge is built (and subscribed
/// to its coordinator's events) on first use, kept while its coordinator is the process's current one (`isCurrent`,
/// `CallStack.isCurrent` in production), and rebuilt once an account teardown retired that coordinator.
@MainActor
final class CallKitBridgeSlot {
    var reporter: (any CallSystemReporting)?
    private(set) var current: CallKitBridge?
    /// The subscription of the last bridge built (`CallKitBridge.start`), for callers that must wait for it.
    private(set) var starting: Task<Void, Never>?
    private let launchState: @MainActor () -> LaunchState
    private let isCurrent: (CallCoordinator) -> Bool
    private let make: @MainActor (DeviceCredential, any CallSystemReporting) -> CallKitBridge

    init(
        launchState: @escaping @MainActor () -> LaunchState,
        isCurrent: @escaping (CallCoordinator) -> Bool = { CallStack.isCurrent($0) },
        make: @escaping @MainActor (DeviceCredential, any CallSystemReporting) -> CallKitBridge
    ) {
        self.launchState = launchState
        self.isCurrent = isCurrent
        self.make = make
    }

    func resolve() -> CallKitBridge? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        guard let reporter else { return nil }
        if let current, isCurrent(current.coordinator) {
            return current
        }
        guard case let .registered(credential) = launchState() else { return nil }
        let bridge = make(credential, reporter)
        current = bridge
        starting = Task { await bridge.start() }
        return bridge
    }
}
