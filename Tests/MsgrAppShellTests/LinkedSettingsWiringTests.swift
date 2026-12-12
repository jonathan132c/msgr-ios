import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
@testable import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-32.15-IOS production wiring: the shell maps its account mode to the Settings mode WITHOUT a size class, the
/// mode reaches the Privacy model, the Linked devices factory scopes to the credential's own device id, the Secure
/// backups route never builds recovery-key setup on a linked device, and the split list's meta follows the gated rows.
@MainActor
final class LinkedSettingsWiringTests: XCTestCase {
    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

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

    private func privacy(mode: SettingsAccountMode, linked: Int? = 3) -> PrivacySettingsModel {
        PrivacySettingsModel(
            accountMode: mode,
            store: MemoryPreferences(),
            registrationLock: NoRegistrationLock(),
            appLock: nil,
            account: AccountSummary(
                username: nil,
                linkedDevices: linked.map { LinkedDeviceCount(linked: $0, limit: 5) },
                backupState: .off
            )
        )
    }

    private func makeEnvironment() throws -> AppEnvironment {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteStubURLProtocol.self]
        return AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(
                database: fixture.launch,
                baseURL: fixture.server.client.baseURL,
                session: URLSession(configuration: config)
            ),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
    }

    // MARK: Mode mapping

    /// An iPad is the linked device; every other device, a Duo unfolded to regular width included, is the phone. The
    /// mapping reads the mode only (`AccountMode.resolve(isPad:)` is the one idiom reader).
    func testPadMapsToLinkedDeviceSettingsMode() {
        XCTAssertEqual(AccountMode.pad.settingsMode, .linkedDevice)
        XCTAssertEqual(AccountMode.phone.settingsMode, .phone)
        XCTAssertEqual(AccountMode.resolve(isPad: true).settingsMode, .linkedDevice)
        XCTAssertEqual(AccountMode.resolve(isPad: false).settingsMode, .phone, "an iPhone Duo keeps every control")
    }

    func testMakePrivacySettingsCarriesTheMode() throws {
        let environment = try makeEnvironment()
        let fixture = try XCTUnwrap(fixture)
        for mode in SettingsAccountMode.allCases {
            let model = environment.makePrivacySettings(
                credential: fixture.credential, appLock: environment.makeAppLock(), mode: mode
            )
            XCTAssertEqual(model.accountMode, mode)
            XCTAssertEqual(
                model.sections.flatMap(\.rows).contains { $0.kind == .registrationLock }, mode == .phone
            )
        }
    }

    // MARK: Linked devices

    func testLinkedDevicesFactoryForLinkedModeScopesToTheCredentialsDeviceId() throws {
        let environment = try makeEnvironment()
        let linkedCredential = DeviceCredential(aci: "A", deviceId: 2, password: "p")
        XCTAssertEqual(
            environment.makeLinkedDevices(credential: linkedCredential, privacy: privacy(mode: .linkedDevice)).scope,
            .thisDevice(id: 2)
        )
        XCTAssertEqual(
            environment.makeLinkedDevices(credential: linkedCredential, privacy: privacy(mode: .phone)).scope,
            .account
        )
    }

    // MARK: Secure backups

    private func countingSecureBackups(_ counter: Counter) -> SecureBackupsFactory {
        {
            counter.count += 1
            return BackupSetupModel(
                enroller: PrivacySettingsFixture.BackupService(),
                pasteboard: NullPasteboard(),
                printer: NoRecoveryKeyPrinter(),
                makeKey: { PrivacySettingsFixture.recoveryKey },
                pickGroups: { PrivacySettingsFixture.confirmationGroups },
                onStateChanged: { _ in }
            )
        }
    }

    private final class Counter {
        var count = 0
    }

    func testSecureBackupsRouteForLinkedModeIsReadOnlyAndNeverBuildsSetup() {
        let counter = Counter()
        let linked = ShellDestinations(
            privacy: privacy(mode: .linkedDevice), makeSecureBackups: countingSecureBackups(counter)
        )
        XCTAssertEqual(
            SettingsRowBuilder.secureBackupsSurface(in: linked.privacy?.accountMode ?? .phone), .phoneStatusReadOnly
        )
        _ = SettingsSplitDetail.routeScreen(.secureBackups, destinations: linked, push: { _ in }, pop: {}).body
        XCTAssertEqual(counter.count, 0, "recovery-key setup was built on a linked device")

        let phone = ShellDestinations(
            privacy: privacy(mode: .phone), makeSecureBackups: countingSecureBackups(counter)
        )
        _ = SettingsSplitDetail.routeScreen(.secureBackups, destinations: phone, push: { _ in }, pop: {}).body
        XCTAssertEqual(counter.count, 1, "the phone's Secure backups screen is built as before")
    }

    // MARK: Split list

    func testSplitMetaFollowsTheGatedRows() {
        let linked = ShellDestinations(privacy: privacy(mode: .linkedDevice))
        XCTAssertEqual(SettingsSplitPresenter.meta(for: .linkedDevices, destinations: linked, appearance: nil), "")
        XCTAssertEqual(
            SettingsSplitPresenter.meta(for: .secureBackups, destinations: linked, appearance: nil),
            "Managed on your phone"
        )
        let phone = ShellDestinations(privacy: privacy(mode: .phone))
        XCTAssertEqual(SettingsSplitPresenter.meta(for: .linkedDevices, destinations: phone, appearance: nil), "3")
        XCTAssertEqual(SettingsSplitPresenter.meta(for: .secureBackups, destinations: phone, appearance: nil), "Off")
    }
}
