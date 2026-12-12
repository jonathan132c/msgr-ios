@testable import MsgrAppShell
import MsgrCore
import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-32.7-IOS: the Settings split's pages (design/msgr/iPadSettings.dc.html `groupDefs`), which of them open a
/// screen, the list's meta text and the style's values against the artboard's inline styles.
@MainActor
final class SettingsSplitPageTests: XCTestCase {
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

    private func privacy(linked: Int?, backup: BackupState = .off) -> PrivacySettingsModel {
        PrivacySettingsModel(
            accountMode: .phone,
            store: MemoryPreferences(),
            registrationLock: NoRegistrationLock(),
            appLock: nil,
            account: AccountSummary(
                username: nil,
                linkedDevices: linked.map { LinkedDeviceCount(linked: $0, limit: 5) },
                backupState: backup
            )
        )
    }

    private var fullyWired: ShellDestinations {
        ShellDestinations(
            privacy: privacy(linked: 2),
            makeProfile: { fatalError("opens(in:) never builds a screen") },
            makeNotifications: { nil },
            makeLinkedDevices: { fatalError("opens(in:) never builds a screen") },
            makeSecureBackups: { fatalError("opens(in:) never builds a screen") }
        )
    }

    // MARK: Pages

    func testTheGroupsAreTheArtboardsInItsOrderWithItsLabels() {
        XCTAssertEqual(
            SettingsPage.groups.map { $0.map(\.title) },
            [
                ["Account", "Linked devices", "Appearance"],
                ["Chats", "Stories", "Notifications", "Privacy", "Data and storage", "Secure backups"],
                ["Help"],
            ]
        )
        XCTAssertEqual(SettingsPage.profile.title, "You")
    }

    func testEveryPageIsListedOnceAndHasAUniqueKebabIdentifier() {
        let listed = SettingsPage.groups.flatMap(\.self) + [.profile]
        XCTAssertEqual(Set(listed), Set(SettingsPage.allCases))
        XCTAssertEqual(listed.count, SettingsPage.allCases.count)
        let identifiers = SettingsPage.allCases.map(\.identifier)
        XCTAssertEqual(Set(identifiers).count, identifiers.count)
        for identifier in identifiers {
            XCTAssertNotNil(
                identifier.wholeMatch(of: /settings-split-row-[a-z]+(-[a-z]+)*/), "\(identifier) is not kebab-case"
            )
        }
        XCTAssertEqual(SettingsPage.dataAndStorage.identifier, "settings-split-row-data-and-storage")
    }

    func testOnlyPagesWithAnExistingScreenOpen() {
        let wired = fullyWired
        let opening: [SettingsPage] = [
            .profile, .linkedDevices, .appearance, .notifications, .privacy, .secureBackups,
        ]
        for page in SettingsPage.allCases {
            XCTAssertEqual(page.opens(in: wired), opening.contains(page), "\(page)")
        }
    }

    func testAPageWhoseFactoryIsAbsentDoesNotOpen() {
        let bare = ShellDestinations()
        XCTAssertFalse(SettingsPage.privacy.opens(in: bare))
        XCTAssertFalse(SettingsPage.profile.opens(in: bare))
        XCTAssertFalse(SettingsPage.notifications.opens(in: bare))
        XCTAssertTrue(SettingsPage.appearance.opens(in: bare), "Appearance needs only the shared model")
    }

    func testEveryOpeningPageHasARootScreenAndTheRestHaveNone() {
        XCTAssertEqual(SettingsPage.privacy.route, .privacy)
        XCTAssertEqual(SettingsPage.profile.route, .profile)
        XCTAssertEqual(SettingsPage.notifications.route, .notifications)
        XCTAssertEqual(SettingsPage.linkedDevices.route, .linkedDevices)
        XCTAssertEqual(SettingsPage.secureBackups.route, .secureBackups)
        XCTAssertNil(SettingsPage.appearance.route, "Appearance draws its own page")
        for page in [SettingsPage.account, .chats, .stories, .dataAndStorage, .help] {
            XCTAssertNil(page.route)
        }
    }

    // MARK: Meta

    func testTheLinkedDevicesMetaIsTheBareCount() {
        let destinations = ShellDestinations(privacy: privacy(linked: 2))
        XCTAssertEqual(
            SettingsSplitPresenter.meta(for: .linkedDevices, destinations: destinations, appearance: nil), "2"
        )
        XCTAssertEqual(
            SettingsSplitPresenter.meta(
                for: .linkedDevices, destinations: ShellDestinations(privacy: privacy(linked: nil)), appearance: nil
            ),
            ""
        )
    }

    func testTheAppearanceMetaIsTheChosenAppearance() {
        let model = AppearanceSettingModel(store: nil)
        func meta(_ appearance: AppearanceSettingModel?) -> String {
            SettingsSplitPresenter.meta(for: .appearance, destinations: ShellDestinations(), appearance: appearance)
        }
        XCTAssertEqual(meta(model), "System")
        model.select(.dark)
        XCTAssertEqual(meta(model), "Dark")
        XCTAssertEqual(meta(nil), "System")
    }

    func testTheSecureBackupsMetaIsThePrivacyRowsOwnValue() throws {
        for state in [BackupState.off, .pendingFirstBackup, .on] {
            let model = privacy(linked: nil, backup: state)
            let row = try XCTUnwrap(model.sections.flatMap(\.rows).first { $0.kind == .secureBackups })
            XCTAssertEqual(
                SettingsSplitPresenter.meta(
                    for: .secureBackups, destinations: ShellDestinations(privacy: model), appearance: nil
                ),
                row.valueText
            )
        }
    }

    func testEveryOtherPageHasNoMeta() {
        let destinations = fullyWired
        let rest: [SettingsPage] = [
            .profile, .account, .chats, .stories, .notifications, .privacy, .dataAndStorage, .help,
        ]
        for page in rest {
            XCTAssertEqual(SettingsSplitPresenter.meta(for: page, destinations: destinations, appearance: nil), "")
        }
    }

    // MARK: Style

    func testTheListColumnMatchesTheArtboard() {
        XCTAssertEqual(SettingsSplitStyle.listWidth, 380)
        XCTAssertEqual(SettingsSplitStyle.borderWidth, 1)
        XCTAssertEqual(SettingsSplitStyle.topBarHeight, 56)
        XCTAssertEqual(SettingsSplitStyle.backHeight, 44)
        XCTAssertEqual(SettingsSplitStyle.paneGap, 16)
        XCTAssertEqual(SettingsSplitStyle.profileRowMinHeight, 76)
        XCTAssertEqual(SettingsSplitStyle.profileAvatarSize, 52)
        XCTAssertEqual(SettingsSplitStyle.groupPadding, 4)
        XCTAssertEqual(SettingsSplitStyle.rowHeight, 44)
        XCTAssertEqual(SettingsSplitStyle.rowSpacing, 12)
        XCTAssertEqual(MsgrMetric.settingsSplitTitleSize, 30)
        XCTAssertEqual(SettingsSplitStyle.titleTracking, -0.5)
        XCTAssertEqual(SettingsSplitStyle.panePadding, EdgeInsets(top: 0, leading: 16, bottom: 20, trailing: 16))
    }

    func testTheDetailColumnMatchesTheArtboard() {
        XCTAssertEqual(SettingsSplitStyle.detailPadding, EdgeInsets(top: 12, leading: 56, bottom: 20, trailing: 56))
        XCTAssertEqual(SettingsSplitStyle.detailGap, 10)
        XCTAssertEqual(MsgrMetric.settingsSplitPageTitleSize, 28)
        XCTAssertEqual(SettingsSplitStyle.pageTitleTracking, -0.4)
        XCTAssertEqual(
            SettingsSplitStyle.pageTitlePadding, EdgeInsets(top: 12, leading: 4, bottom: 14, trailing: 4)
        )
    }

    func testTheFillsAreTheExistingTokens() {
        XCTAssertEqual(SettingsSplitStyle.listFill, MsgrColor.sidebarFill)
        XCTAssertEqual(SettingsSplitStyle.border, MsgrColor.raised)
        XCTAssertEqual(SettingsSplitStyle.selectedRowFill, MsgrColor.accentFade)
        XCTAssertEqual(SettingsSplitStyle.selectedInk, MsgrColor.onAccent)
        XCTAssertEqual(SettingsSplitStyle.selectedMetaInk, MsgrColor.onAccentMuted)
        XCTAssertEqual(SettingsSplitStyle.groupFill, MsgrColor.surface)
        XCTAssertEqual(SettingsSplitStyle.detailBackground, MsgrColor.background)
    }
}
