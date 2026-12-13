import Foundation
import GameController
@testable import MsgrAppShell
import XCTest

/// MSGR-32.3-IOS: `HardwareKeyboardMonitor` reads its probe at creation and again on GameController's keyboard connect
/// and disconnect notifications, over a private notification centre and a fake probe (no keyboard needed).
@MainActor
final class HardwareKeyboardMonitorTests: XCTestCase {
    private final class FakeKeyboard {
        var isConnected: Bool

        init(isConnected: Bool) {
            self.isConnected = isConnected
        }
    }

    func testTheProbeIsReadAtCreation() {
        let attached = FakeKeyboard(isConnected: true)
        XCTAssertTrue(HardwareKeyboardMonitor(center: NotificationCenter()) { attached.isConnected }.isAttached)
        let detached = FakeKeyboard(isConnected: false)
        XCTAssertFalse(HardwareKeyboardMonitor(center: NotificationCenter()) { detached.isConnected }.isAttached)
    }

    func testConnectingAndDisconnectingAKeyboardFlipsIsAttached() async {
        let center = NotificationCenter()
        let keyboard = FakeKeyboard(isConnected: false)
        let monitor = HardwareKeyboardMonitor(center: center) { keyboard.isConnected }
        XCTAssertFalse(monitor.isAttached)

        keyboard.isConnected = true
        center.post(name: .GCKeyboardDidConnect, object: nil)
        await waitForSplit("the monitor sees the keyboard connect") { monitor.isAttached }

        keyboard.isConnected = false
        center.post(name: .GCKeyboardDidDisconnect, object: nil)
        await waitForSplit("the monitor sees the keyboard disconnect") { !monitor.isAttached }
    }

    func testTheSignalChangesOnlyWhenAKeyboardNotificationArrives() {
        let center = NotificationCenter()
        let keyboard = FakeKeyboard(isConnected: false)
        let monitor = HardwareKeyboardMonitor(center: center) { keyboard.isConnected }
        keyboard.isConnected = true
        XCTAssertFalse(monitor.isAttached, "the probe was read again with no notification")
        monitor.refresh()
        XCTAssertTrue(monitor.isAttached)
    }
}
