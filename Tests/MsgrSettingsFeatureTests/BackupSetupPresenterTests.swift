import Foundation
import MsgrCore
import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-9.3-IOS AC4/AC6 (presenter and style): the artboard's exact copy, the 16-group grid with its checkerboard, the
/// tokens behind every role, and the Privacy row's honest Secure backups value.
final class BackupSetupPresenterTests: XCTestCase {
    private static let key: RecoveryKey = {
        guard let key = RecoveryKey(bytes: Data((0 ..< 40).map { UInt8($0) })) else {
            preconditionFailure("40 bytes")
        }
        return key
    }()

    func testStepTwoCarriesTheArtboardsExactCopy() {
        XCTAssertEqual(BackupSetupPresenter.stepLabel(.saveKey), "Secure backups · step 2 of 3")
        XCTAssertEqual(BackupSetupPresenter.stepLabel(.explain), "Secure backups · step 1 of 3")
        XCTAssertEqual(BackupSetupPresenter.stepLabel(.confirm), "Secure backups · step 3 of 3")
        XCTAssertEqual(BackupSetupPresenter.title(.saveKey), "Save your recovery key")
        XCTAssertEqual(
            BackupSetupPresenter.keyExplanation,
            "This key was made on your phone and is the only way to open your backup. We never receive it and cannot "
                + "reset it."
        )
        XCTAssertEqual(BackupSetupPresenter.exampleKeyLabel, "Example key · 64 characters")
        XCTAssertEqual(BackupSetupPresenter.copyLabel, "Copy recovery key")
        XCTAssertEqual(BackupSetupPresenter.passwordManagerLabel, "Password manager")
        XCTAssertEqual(BackupSetupPresenter.printLabel, "Print or write down")
        XCTAssertEqual(
            BackupSetupPresenter.acknowledgment,
            "I understand that if I lose this key, my backup is gone for good and nobody can recover it."
        )
        XCTAssertEqual(BackupSetupPresenter.turnOnLabel, "Turn on backups")
        XCTAssertEqual(BackupSetupPresenter.footnote, "Daily over Wi-Fi. Turning backups off deletes the stored copy.")
    }

    func testTheTierCardsAreFreeAndPaidAsDrawn() {
        let cards = BackupSetupPresenter.tierCards
        XCTAssertEqual(cards.map(\.tier), [.free, .paid])
        XCTAssertEqual(cards.map(\.eyebrow), ["Free", "US$1.99 a month"])
        XCTAssertEqual(cards.map(\.title), ["All text", "All media"])
        XCTAssertEqual(cards.map(\.detail), ["Plus your last 45 days of media", "Full history, up to 100 GB"])
        XCTAssertEqual(cards.map(\.accessibilityIdentifier), ["backup-setup-tier-free", "backup-setup-tier-paid"])
    }

    func testTheGridIsSixteenGroupsOfFourInTheArtboardsCheckerboard() {
        let cells = BackupSetupPresenter.cells(Self.key)
        XCTAssertEqual(cells.count, 16)
        XCTAssertEqual(cells.map(\.text), Self.key.groups)
        XCTAssertTrue(cells.allSatisfy { $0.text.count == 4 })
        XCTAssertEqual(cells.map(\.accessibilityIdentifier), (0 ..< 16).map { "recovery-key-group-\($0)" })
        // Backups.dc.html: color = (floor(i / 4) + i) % 2 == 0 ? text : accent.
        let accent = cells.map(\.isAccent)
        XCTAssertEqual(accent, (0 ..< 16).map { ($0 / 4 + $0) % 2 == 1 })
        XCTAssertEqual(Array(accent[0 ..< 8]), [false, true, false, true, true, false, true, false])
    }

    func testTheGridColorsAreTheTextAndAccentTokens() {
        XCTAssertEqual(BackupSetupStyle.groupForeground(isAccent: false), MsgrColor.text)
        XCTAssertEqual(BackupSetupStyle.groupForeground(isAccent: true), MsgrColor.accent)
        XCTAssertEqual(BackupSetupStyle.groupFace, MsgrFont.monoMedium)
        XCTAssertEqual(BackupSetupStyle.gridColumns, 4)
    }

    func testEveryControlIsAtLeast44PointsAndStylesMapToTokens() {
        XCTAssertGreaterThanOrEqual(BackupSetupStyle.minHitTarget, 44)
        XCTAssertGreaterThanOrEqual(BackupSetupStyle.actionHeight, 44)
        XCTAssertGreaterThanOrEqual(BackupSetupStyle.primaryHeight, 44)
        XCTAssertGreaterThanOrEqual(BackupSetupStyle.fieldHeight, 44)
        XCTAssertEqual(BackupSetupStyle.tierFill(selected: true), MsgrColor.timerSelectedFill)
        XCTAssertNil(BackupSetupStyle.tierFill(selected: false))
        XCTAssertEqual(BackupSetupStyle.tierBorder(selected: true), MsgrColor.accent)
        XCTAssertEqual(BackupSetupStyle.tierBorder(selected: false), MsgrColor.border)
        XCTAssertEqual(BackupSetupStyle.ackBackground, MsgrColor.warnTint)
        XCTAssertEqual(BackupSetupStyle.ackForeground, MsgrColor.warn)
        // MSGR-27.7-IOS: the enabled primary button is the shared accent fade.
        XCTAssertEqual(BackupSetupStyle.primaryEnabledFill, MsgrColor.accentFade)
        XCTAssertEqual(BackupSetupStyle.primaryDisabledFill, MsgrColor.surface2)
        XCTAssertEqual(BackupSetupStyle.primaryFill(enabled: true), .fade(MsgrColor.accentFade))
        XCTAssertEqual(BackupSetupStyle.primaryFill(enabled: false), .flat(MsgrColor.surface2))
        XCTAssertEqual(BackupSetupStyle.cardBackground, MsgrColor.surface)
    }

    func testThePrintedPageHoldsTheKeyFourGroupsToALine() {
        let lines = BackupSetupPresenter.printText(Self.key).split(separator: "\n", omittingEmptySubsequences: false)
        for line in ["aaas ea2e awda qcaj", "bifs 2diq b6ib cesv", "cskt nf22 depb yha7", "d2ru aijc enuc kjth"] {
            XCTAssertTrue(lines.contains(Substring(line)), line)
        }
        XCTAssertFalse(lines.contains("kjth"), "groups are printed four to a line")
    }

    // MARK: The Privacy row (AC6)

    private static func secureBackupsRow(_ state: BackupState) throws -> PrivacyRow {
        let sections = PrivacyRowPresenter.sections(
            preferences: .defaults,
            account: AccountSummary(username: nil, linkedDevices: nil, backupState: state)
        )
        return try XCTUnwrap(sections.flatMap(\.rows).first { $0.kind == .secureBackups })
    }

    func testTheSecureBackupsRowOpensSetupAndReadsOff() throws {
        let row = try Self.secureBackupsRow(.off)
        XCTAssertTrue(row.isInteractive, "the row opens recovery-key setup")
        XCTAssertTrue(row.showsChevron)
        XCTAssertEqual(row.valueText, "Off")
        XCTAssertEqual(row.accessibilityIdentifier, "privacy-row-secure-backups")
    }

    func testAfterSetupTheRowReportsPendingFirstBackupNeverATimestamp() throws {
        let row = try Self.secureBackupsRow(.pendingFirstBackup)
        XCTAssertEqual(row.valueText, "Pending first backup")
        XCTAssertNil(row.valueText.range(of: #"\d"#, options: .regularExpression), "no date, time or count")
        XCTAssertNotEqual(row.valueText, "On")
        XCTAssertEqual(try Self.secureBackupsRow(.on).valueText, "On")
    }

    @MainActor
    func testSetBackupStateMovesOnlyTheSecureBackupsRow() throws {
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: InMemoryPreferences(),
            registrationLock: NoRegistrationLock(),
            appLock: nil,
            account: AccountSummary(
                username: "rowan.42",
                linkedDevices: LinkedDeviceCount(linked: 2, limit: 5),
                backupState: .off
            )
        )
        model.setBackupState(.pendingFirstBackup)
        XCTAssertEqual(model.account.backupState, .pendingFirstBackup)
        XCTAssertEqual(model.account.username, "rowan.42")
        XCTAssertEqual(model.account.linkedDevices, LinkedDeviceCount(linked: 2, limit: 5))
        XCTAssertFalse(model.account.backupsOn)
        let row = try XCTUnwrap(model.sections.flatMap(\.rows).first { $0.kind == .secureBackups })
        XCTAssertEqual(row.valueText, "Pending first backup")
    }

    private final class InMemoryPreferences: PrivacyPreferencesStoring, @unchecked Sendable {
        private var stored = PrivacyPreferences.defaults

        func load() throws -> PrivacyPreferences {
            stored
        }

        func save(_ preferences: PrivacyPreferences) throws {
            stored = preferences
        }
    }

    private struct NoRegistrationLock: RegistrationLockSetting {
        func set(pin _: RegistrationLockPin) async throws {}
        func clear() async throws {}
    }
}
