import AppKit
import Foundation
import MsgrCore
import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// The sensitive screen the hosted setup view published, signalled to the test as it arrives.
private final class PublishedBackupScreen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: SensitiveScreen?
    let arrived = XCTestExpectation(description: "the setup screen published its sensitive-screen registration")

    var screen: SensitiveScreen? {
        lock.withLock { value }
    }

    func record(_ screen: SensitiveScreen?) {
        guard let screen else { return }
        let first = lock.withLock {
            defer { value = screen }
            return value == nil
        }
        if first {
            arrived.fulfill()
        }
    }
}

private struct NoEnrollment: BackupEnrolling {
    func enroll(_: RecoveryKey, tier _: BackupTier) async throws(BackupEnrollError) {}
}

private struct NoPasteboard: RecoveryKeyPasteboard {
    func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
}

/// MSGR-9.3-IOS AC5 ("all from the sensitive screen"): secure-backup setup hosted in an AppKit window on macOS
/// registers
/// as the sensitive `.recoveryKey` screen on every step, and its gating state redraws (the simulator UI tests drive it
/// end to end).
@MainActor
final class BackupSetupViewRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)

    private func model() -> BackupSetupModel {
        BackupSetupModel(
            enroller: NoEnrollment(),
            pasteboard: NoPasteboard(),
            printer: NoRecoveryKeyPrinter(),
            makeKey: { PrivacySettingsFixture.recoveryKey },
            pickGroups: { PrivacySettingsFixture.confirmationGroups },
            onStateChanged: { _ in }
        )
    }

    private func draw(_ model: BackupSetupModel, published: PublishedBackupScreen? = nil) throws -> Data {
        let host = NSHostingView(
            rootView: BackupSetupView(model: model, onBack: {})
                .environment(\.msgrBlockScreenshots, false)
                .onPreferenceChange(MsgrSensitiveScreenKey.self) { screen in published?.record(screen) }
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.screen),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the screen did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertEqual(bitmap.size, Self.screen)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }

    func testEveryStepRegistersAsTheSensitiveRecoveryKeyScreen() async throws {
        let steps: [@MainActor (BackupSetupModel) -> Void] = [
            { _ in },
            { $0.beginSaveKey() },
            {
                $0.beginSaveKey()
                $0.acknowledged = true
                $0.continueToConfirmation()
            },
        ]
        for (index, advance) in steps.enumerated() {
            let setup = model()
            advance(setup)
            let published = PublishedBackupScreen()
            _ = try draw(setup, published: published)
            await fulfillment(of: [published.arrived], timeout: 5)
            XCTAssertEqual(published.screen, .recoveryKey, "step \(index + 1)")
        }
    }

    func testTheKeyStepAndTheAcknowledgmentRedraw() throws {
        let explain = model()
        let saveKey = model()
        saveKey.beginSaveKey()
        let acknowledged = model()
        acknowledged.beginSaveKey()
        acknowledged.acknowledged = true

        let explainPixels = try draw(explain)
        let keyPixels = try draw(saveKey)
        XCTAssertNotEqual(explainPixels, keyPixels, "step 2 drew step 1")
        XCTAssertEqual(keyPixels, try draw(saveKey), "the same state drew different pixels")
        XCTAssertNotEqual(keyPixels, try draw(acknowledged), "checking the acknowledgment did not redraw")
    }

    /// MSGR-9.4-IOS: the configured screen draws Back up now (Last backup card + the primary button, never below the
    /// 44 pt hit target) only when a runner is wired, and a failed run redraws with its error.
    func testTheConfiguredScreenDrawsBackUpNowAndRedrawsAFailure() async throws {
        func configured(_ backupNow: BackupNowModel?) -> BackupSetupModel {
            BackupSetupModel(
                enroller: NoEnrollment(),
                pasteboard: NoPasteboard(),
                printer: NoRecoveryKeyPrinter(),
                readState: { .configured(.pendingFirstBackup) },
                backupNow: backupNow,
                onStateChanged: { _ in }
            )
        }
        let failing = BackupNowModel(runner: FailingRuns())
        let withButton = configured(failing)
        let plainPixels = try draw(configured(nil))
        let buttonPixels = try draw(withButton)
        XCTAssertNotEqual(plainPixels, buttonPixels, "Back up now did not draw")
        await failing.backUpNow()
        XCTAssertEqual(failing.failure, .failed)
        XCTAssertNotEqual(buttonPixels, try draw(withButton), "the failure did not redraw")
        XCTAssertGreaterThanOrEqual(BackupSetupStyle.backUpNowHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(MsgrMetric.minHitTarget, 44)
    }
}

private struct FailingRuns: BackupRunning {
    func lastSuccess() async -> Date? {
        nil
    }

    func runBackup() async throws(BackupNowError) -> Date {
        throw .failed
    }
}
