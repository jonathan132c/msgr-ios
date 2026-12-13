import Foundation
import Observation
#if canImport(GameController)
    import GameController
#endif

/// Whether a hardware keyboard is attached (MSGR-32.3-IOS): the signal behind the composer's "Return to send" hint and
/// Return-to-send. It is read from GameController's keyboard (`GCKeyboard.coalesced`), never from the device idiom, so
/// an iPad with no keyboard shows no hint and an iPhone with one does (`layout_idiom.py` stays green).
///
/// The probe is read at creation and again on every connect / disconnect notification, so attaching or detaching a
/// keyboard flips `isAttached` live. Both the probe and the notification centre are injected: the tests drive them
/// without a keyboard. A DEBUG UI-test launch may force the answer (`UITestHardwareKeyboard`), because the simulator's
/// own keyboard state is not reliable.
@MainActor @Observable
final class HardwareKeyboardMonitor {
    private(set) var isAttached: Bool
    @ObservationIgnored private let probe: () -> Bool
    @ObservationIgnored private let subscriptions: NotificationSubscriptions

    init(center: NotificationCenter = .default, probe: @escaping () -> Bool) {
        self.probe = probe
        isAttached = probe()
        subscriptions = NotificationSubscriptions(center: center)
        #if canImport(GameController)
            let names: [Notification.Name] = [.GCKeyboardDidConnect, .GCKeyboardDidDisconnect]
            for name in names {
                subscriptions.add(name: name) { [weak self] in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        #endif
    }

    /// Re-reads the probe.
    func refresh() {
        isAttached = probe()
    }

    /// The live monitor: a DEBUG UI-test launch's forced answer when it names one, else GameController's.
    static func live() -> HardwareKeyboardMonitor {
        #if DEBUG
            if let forced = UITestHardwareKeyboard.override() {
                return HardwareKeyboardMonitor { forced }
            }
        #endif
        return HardwareKeyboardMonitor(probe: liveProbe)
    }

    nonisolated static func liveProbe() -> Bool {
        #if canImport(GameController)
            GCKeyboard.coalesced != nil
        #else
            false
        #endif
    }
}

/// The monitor's notification observers, removed when the monitor goes away (a deinit is nonisolated).
private final class NotificationSubscriptions: @unchecked Sendable {
    private let center: NotificationCenter
    private var tokens: [any NSObjectProtocol] = []

    init(center: NotificationCenter) {
        self.center = center
    }

    func add(name: Notification.Name, _ handler: @escaping @Sendable () -> Void) {
        tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in handler() })
    }

    deinit {
        for token in tokens {
            center.removeObserver(token)
        }
    }
}
