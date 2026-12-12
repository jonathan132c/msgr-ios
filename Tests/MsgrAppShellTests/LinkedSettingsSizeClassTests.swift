import AppKit
import Foundation
@testable import MsgrAppShell
import MsgrCore
import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-32.15-IOS AC3 over the real screens: the Privacy list, the Secure backups and Linked devices screens,
/// hosted in an AppKit window with the horizontal size class forced to compact and to regular, show the linked
/// device's read-only screens and hide the phone's controls at BOTH sizes — and show the phone's controls at both
/// too (a Duo unfolded to regular width is the phone). These check which elements are present, not measured layout.
@MainActor
final class LinkedSettingsSizeClassTests: XCTestCase {
    private static let sizes: [(name: String, value: UserInterfaceSizeClass)] = [
        ("compact", .compact), ("regular", .regular),
    ]

    private struct NoRegistrationLock: RegistrationLockSetting {
        func set(pin _: RegistrationLockPin) async throws {}
        func clear() async throws {}
    }

    private final class MemoryPreferences: PrivacyPreferencesStoring, @unchecked Sendable {
        func load() throws -> PrivacyPreferences {
            .defaults
        }

        func save(_: PrivacyPreferences) throws {}
        func loadDiscoverabilityChoice() throws -> FindByNumber? {
            nil
        }

        func saveDiscoverabilityChoice(_: FindByNumber) throws {}
        func markDiscoverabilitySynced(_: FindByNumber) throws {}
    }

    private struct NullPasteboard: RecoveryKeyPasteboard {
        func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
    }

    /// The account: this phone (1) and four linked devices, "iPad" being device 4.
    private func destinations(mode: SettingsAccountMode) -> ShellDestinations {
        let privacy = PrivacySettingsModel(
            accountMode: mode,
            store: MemoryPreferences(),
            registrationLock: NoRegistrationLock(),
            appLock: nil
        )
        return ShellDestinations(
            privacy: privacy,
            makeLinkedDevices: {
                let service = PrivacySettingsFixture.DeviceService()
                let own = SettingsRowBuilder.linkedDevicesSurface(in: mode, ownDeviceId: 4)
                return LinkedDevicesModel(
                    listing: service,
                    linking: service,
                    scope: own == .accountDevices ? .account : .thisDevice(id: 4)
                )
            },
            makeSecureBackups: {
                BackupSetupModel(
                    enroller: PrivacySettingsFixture.BackupService(),
                    pasteboard: NullPasteboard(),
                    printer: NoRecoveryKeyPrinter(),
                    makeKey: { PrivacySettingsFixture.recoveryKey },
                    pickGroups: { PrivacySettingsFixture.confirmationGroups },
                    onStateChanged: { _ in }
                )
            }
        )
    }

    /// Hosts `route`'s screen at `sizeClass` and returns the accessibility identifiers on screen once `marker` is.
    private func identifiers(
        _ route: SettingsRoute,
        mode: SettingsAccountMode,
        sizeClass: UserInterfaceSizeClass,
        waitingFor marker: String
    ) async throws -> Set<String> {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: true as NSNumber,
            with: "AXEnhancedUserInterface"
        )
        let screen = SettingsSplitDetail.routeScreen(
            route, destinations: destinations(mode: mode), push: { _ in }, pop: {}
        )
        let size = CGSize(width: 700, height: 900)
        let host = NSHostingView(
            rootView: screen
                .environment(\.horizontalSizeClass, sizeClass)
                .environment(\.msgrBlockScreenshots, false)
                .frame(width: size.width, height: size.height)
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        return try await eventually("\(marker) at \(sizeClass)", timeout: .seconds(15)) {
            host.layoutSubtreeIfNeeded()
            var found = Set<String>()
            var nodes: [AnyObject] = [host]
            var seen = Set<ObjectIdentifier>()
            while let node = nodes.popLast() {
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                if let identifier = node.accessibilityIdentifier?(), !identifier.isEmpty {
                    found.insert(identifier)
                }
                nodes += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            }
            return found.contains(marker) ? found : nil
        }
    }

    /// The phone-only rows of the hosted Privacy list (AC1 / AC3).
    private static let phoneOnlyRows = [
        "privacy-row-registration-lock", "privacy-row-change-number", "privacy-row-delete-account",
    ]

    func testPhoneModePrivacyListHasEveryPhoneOnlyRowAtCompactAndRegular() async throws {
        for (name, sizeClass) in Self.sizes {
            let found = try await identifiers(
                .privacy, mode: .phone, sizeClass: sizeClass, waitingFor: "privacy-row-delete-account"
            )
            for row in Self.phoneOnlyRows {
                XCTAssertTrue(found.contains(row), "\(row) missing on the phone at \(name)")
            }
        }
    }

    func testLinkedModePrivacyListHasNoPhoneOnlyRowAtCompactAndRegular() async throws {
        for (name, sizeClass) in Self.sizes {
            let found = try await identifiers(
                .privacy, mode: .linkedDevice, sizeClass: sizeClass, waitingFor: "privacy-row-secure-backups"
            )
            for row in Self.phoneOnlyRows {
                XCTAssertFalse(found.contains(row), "\(row) shown on a linked device at \(name)")
            }
        }
    }

    func testLinkedModeShowsReadOnlyBackupStatusAtCompactAndRegular() async throws {
        for (name, sizeClass) in Self.sizes {
            let found = try await identifiers(
                .secureBackups, mode: .linkedDevice, sizeClass: sizeClass, waitingFor: "linked-backup-status"
            )
            XCTAssertTrue(found.contains("linked-backup-status-value"), name)
            XCTAssertFalse(found.contains("backup-setup-title"), "recovery-key setup shown at \(name)")
            XCTAssertFalse(found.contains("backup-setup-copy"), "a recovery key is offered at \(name)")
        }
    }

    func testPhoneModeKeepsRecoveryKeySetupAtCompactAndRegular() async throws {
        for (name, sizeClass) in Self.sizes {
            let found = try await identifiers(
                .secureBackups, mode: .phone, sizeClass: sizeClass, waitingFor: "backup-setup-title"
            )
            XCTAssertFalse(found.contains("linked-backup-status"), "the read-only status replaced setup at \(name)")
        }
    }

    func testLinkedModeShowsOwnStatusNotThePhonesListAtCompactAndRegular() async throws {
        for (name, sizeClass) in Self.sizes {
            let found = try await identifiers(
                .linkedDevices, mode: .linkedDevice, sizeClass: sizeClass, waitingFor: "linked-devices-this-device"
            )
            XCTAssertFalse(found.contains("linked-devices-link"), "Link new device shown at \(name)")
            XCTAssertFalse(found.contains("linked-devices-list"), "the phone's list shown at \(name)")
        }
    }

    func testPhoneModeKeepsLinkNewDeviceAtCompactAndRegular() async throws {
        for (name, sizeClass) in Self.sizes {
            let found = try await identifiers(
                .linkedDevices, mode: .phone, sizeClass: sizeClass, waitingFor: "linked-devices-link"
            )
            XCTAssertFalse(found.contains("linked-devices-this-device"), "own-status card replaced the list at \(name)")
        }
    }
}
