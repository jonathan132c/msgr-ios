import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
import UserNotifications
import XCTest

/// MSGR-20.7-IOS AC1: a sounding app banner plays the supplied `notification.wav` (bundled at the main app bundle's
/// root from App/Sounds/), named through `UNNotificationSound(named:)`; every silent banner — the explicit flag, and a
/// later banner of a wake whose first banner already sounded — still carries no sound at all.
final class LocalMessageNotifierSoundTests: XCTestCase {
    /// The exact sound the ticket names, spelled out here rather than read from production code, so a renamed constant
    /// cannot silently move the expectation with it.
    private let supplied = UNNotificationSound(named: UNNotificationSoundName("notification.wav"))

    func testTheSharedSoundIsNamedNotificationWav() {
        XCTAssertEqual(MessageNotificationSound.fileName, "notification.wav")
        XCTAssertEqual(MessageNotificationSound.sound, supplied)
    }

    func testANonSilentBannerCarriesTheSuppliedNotificationSound() {
        let content = LocalMessageNotifier.content(
            title: "Alice", preview: nil, messageID: UUID().uuidString.lowercased(), silent: false
        )

        XCTAssertEqual(content.sound, supplied, "a sounding banner plays notification.wav, not the system default")
        XCTAssertNotEqual(content.sound, .default)
    }

    func testANonSilentPreviewBannerCarriesTheSuppliedNotificationSound() {
        let content = LocalMessageNotifier.content(
            title: "Alice", preview: "See you at 6", messageID: UUID().uuidString.lowercased(), silent: false
        )

        XCTAssertEqual(content.sound, supplied, "the preview decision does not change the sound")
    }

    func testASilentBannerStillHasNoSound() {
        let content = LocalMessageNotifier.content(
            title: "Alice", preview: nil, messageID: UUID().uuidString.lowercased(), silent: true
        )

        XCTAssertNil(content.sound, "a silent banner must not acquire the named sound")
    }

    /// The wake rule end to end through the coalescer `DeliveryModel` consults: the wake's first banner sounds with
    /// the supplied file, a later banner of the same wake (another conversation) is silent, and the next wake's first
    /// banner sounds again.
    func testALaterBannerOfAWakeWhoseFirstBannerSoundedHasNoSound() {
        var coalescer = NewMessageCoalescer()
        coalescer.beginWake()

        let first = banner(for: "Alice", in: &coalescer)
        let later = banner(for: "Bob", in: &coalescer)
        coalescer.endWake()
        coalescer.beginWake()
        let nextWake = banner(for: "Alice", in: &coalescer)
        coalescer.endWake()

        XCTAssertEqual(first?.sound, supplied, "the wake's first banner plays notification.wav")
        XCTAssertNotNil(later, "another conversation still gets its banner in the same wake")
        XCTAssertNil(later?.sound, "a later banner of a wake whose first banner sounded stays silent")
        XCTAssertEqual(nextWake?.sound, supplied, "a new wake's first banner sounds again")
    }

    /// What a wake posts for `title`: nil when the coalescer refuses it, else the production content with `silent`
    /// read BEFORE admission, exactly as `DeliveryModel.newText` decides it inside an alert drain.
    private func banner(for title: String, in coalescer: inout NewMessageCoalescer) -> UNMutableNotificationContent? {
        let silent = coalescer.hasNotifiedInWake
        guard coalescer.admits(title) else { return nil }
        return LocalMessageNotifier.content(
            title: title, preview: nil, messageID: UUID().uuidString.lowercased(), silent: silent
        )
    }
}
