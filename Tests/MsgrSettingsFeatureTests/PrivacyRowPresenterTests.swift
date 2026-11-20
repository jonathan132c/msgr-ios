import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// AC1 (MSGR-4.8-IOS), the half `swift test` can reach: the four section headers and twelve rows in the Privacy
/// artboard's order with its labels and identifiers; that every row now opens something (Secure backups since
/// MSGR-9.3-IOS); the honest live values for rows owned by later tickets.
final class PrivacyRowPresenterTests: XCTestCase {
    private let sections = PrivacyRowPresenter.sections(preferences: .defaults, account: .unknown)

    func testFourSectionsInArtboardOrder() {
        XCTAssertEqual(sections.map(\.title), ["How people reach you", "Messages", "This device", "Account"])
        XCTAssertEqual(sections.map(\.accessibilityIdentifier), [
            "privacy-section-reach",
            "privacy-section-messages",
            "privacy-section-device",
            "privacy-section-account",
        ])
    }

    /// MSGR-5.13-IOS adds Generate link previews; MSGR-23.3-IOS adds Stories after Default timer (fourteen rows).
    func testFourteenRowsInArtboardOrder() {
        let rows = sections.flatMap(\.rows)
        XCTAssertEqual(rows.map(\.label), [
            "Username",
            "Who can see my number",
            "Who can find me by number",
            "Read receipts",
            "Typing indicators",
            "Generate link previews",
            "Default timer for new chats",
            "Stories",
            "App lock",
            "Block screenshots",
            "Always relay calls",
            "Registration lock PIN",
            "Linked devices",
            "Secure backups",
        ])
        let expectedIdentifiers = PrivacyRowKind.allCases.map { "privacy-row-\($0.rawValue)" }
        XCTAssertEqual(rows.map(\.accessibilityIdentifier), expectedIdentifiers)
        XCTAssertEqual(sections.map(\.rows.count), [3, 5, 3, 3])
    }

    /// MSGR-5.13-IOS: the switch reads the stored choice, on by default.
    func testGenerateLinkPreviewsReadsThePreference() {
        XCTAssertEqual(sections.flatMap(\.rows).first { $0.kind == .linkPreviews }?.content, .toggle(isOn: true))
        var preferences = PrivacyPreferences.defaults
        preferences.linkPreviews = false
        let rows = PrivacyRowPresenter.sections(preferences: preferences, account: .unknown).flatMap(\.rows)
        XCTAssertEqual(rows.first { $0.kind == .linkPreviews }?.content, .toggle(isOn: false))
        XCTAssertEqual(rows.first { $0.kind == .linkPreviews }?.accessibilityIdentifier, "privacy-row-link-previews")
    }

    func testTogglesChevronsAndInertRowsFollowTheArtboard() {
        let rows = sections.flatMap(\.rows)
        let toggles = rows.filter {
            if case .toggle = $0.content {
                true
            } else {
                false
            }
        }.map(\.kind)
        XCTAssertEqual(
            toggles,
            [.readReceipts, .typingIndicators, .linkPreviews, .stories, .appLock, .blockScreenshots, .relayCalls]
        )
        XCTAssertEqual(
            rows.filter(\.showsChevron).map(\.kind),
            [.username, .defaultTimer, .linkedDevices, .secureBackups]
        )
        XCTAssertEqual(
            rows.filter { !$0.isInteractive }.map(\.kind),
            [],
            "Default timer (MSGR-5.3-IOS), Linked devices (MSGR-7.3-IOS) and Secure backups (MSGR-9.3-IOS) open their "
                + "screens"
        )
        XCTAssertEqual(
            rows.first { $0.kind == .secureBackups }?.isInteractive,
            true,
            "the Secure backups row opens recovery-key setup (MSGR-9.3-IOS)"
        )
        XCTAssertEqual(
            rows.first { $0.kind == .linkedDevices }?.isInteractive,
            true,
            "the Linked devices row opens the Linked devices screen (MSGR-7.3-IOS)"
        )
        XCTAssertEqual(
            rows.first { $0.kind == .findByNumber }?.isInteractive,
            true,
            "Who can find me by number opens its chooser (MSGR-2.9-IOS)"
        )
        XCTAssertEqual(rows.first { $0.kind == .defaultTimer }?.isInteractive, true)
        XCTAssertEqual(
            rows.first { $0.kind == .username }?.isInteractive,
            true,
            "the Username row opens the Username screen (MSGR-4.9-IOS)"
        )
    }

    func testLiveValuesAreHonestUntilTheirTicketsLand() {
        let values = Dictionary(uniqueKeysWithValues: sections.flatMap(\.rows).map { ($0.kind, $0.valueText) })
        XCTAssertEqual(values[.username], "Not set")
        XCTAssertEqual(values[.numberVisibility], "Nobody")
        XCTAssertEqual(values[.findByNumber], "Everyone")
        XCTAssertEqual(values[.defaultTimer], "Off", "a fresh install's new chats have no timer")
        XCTAssertEqual(values[.registrationLock], "Off")
        XCTAssertEqual(values[.linkedDevices], "None")
        XCTAssertEqual(values[.secureBackups], "Off")
        XCTAssertEqual(values[.blockScreenshots], "On")
        XCTAssertEqual(values[.appLock], "Off")
    }

    func testFindByNumberShowsTheStoredChoiceSeparatelyFromWhoCanSeeMyNumber() {
        var preferences = PrivacyPreferences.defaults
        preferences.findByNumber = .nobody
        preferences.numberVisibility = .everyone
        let values = Dictionary(uniqueKeysWithValues: PrivacyRowPresenter.sections(
            preferences: preferences,
            account: .unknown
        ).flatMap(\.rows).map { ($0.kind, $0.valueText) })
        XCTAssertEqual(values[.findByNumber], "Nobody")
        XCTAssertEqual(values[.numberVisibility], "Everyone")
    }

    func testTheFixtureShowsTheArtboardValues() {
        let rows = PrivacyRowPresenter.sections(
            preferences: PrivacySettingsFixture.preferences,
            account: PrivacySettingsFixture.account
        ).flatMap(\.rows)
        let byKind = Dictionary(uniqueKeysWithValues: rows.map { ($0.kind, $0) })
        XCTAssertEqual(byKind[.username]?.content, .value("rowan.42", isUsername: true))
        XCTAssertEqual(byKind[.linkedDevices]?.valueText, "2 of 5")
        XCTAssertEqual(byKind[.registrationLock]?.valueText, "On")
        XCTAssertEqual(byKind[.appLock]?.content, .toggle(isOn: true))
        XCTAssertEqual(byKind[.relayCalls]?.content, .toggle(isOn: false))
        XCTAssertEqual(byKind[.defaultTimer]?.content, .value("1 week", isUsername: false))
    }

    /// MSGR-7.3-IOS: the Linked devices row reads "N of 5" with N counting this phone.
    func testTheLinkedDevicesRowReadsTheDeviceCount() {
        func value(_ count: Int) -> String? {
            let account = AccountSummary(
                username: nil,
                linkedDevices: LinkedDeviceCount(linked: count, limit: 5),
                backupState: .off
            )
            return PrivacyRowPresenter.sections(preferences: .defaults, account: account)
                .flatMap(\.rows).first { $0.kind == .linkedDevices }?.valueText
        }
        XCTAssertEqual(value(1), "1 of 5")
        XCTAssertEqual(value(5), "5 of 5")
    }

    /// MSGR-5.3-IOS: the row reads the stored default timer with the Timer screen's labels.
    func testTheDefaultTimerRowReadsThePreference() {
        func value(_ seconds: Int) -> String? {
            var preferences = PrivacyPreferences.defaults
            preferences.defaultTimerSeconds = seconds
            return PrivacyRowPresenter.sections(preferences: preferences, account: .unknown)
                .flatMap(\.rows).first { $0.kind == .defaultTimer }?.valueText
        }
        XCTAssertEqual(value(0), "Off")
        XCTAssertEqual(value(30), "30 seconds")
        XCTAssertEqual(value(604_800), "1 week")
        XCTAssertEqual(value(5400), "90 minutes")
    }

    func testRegistrationLockAndVisibilityReadThePreferences() {
        var preferences = PrivacyPreferences.defaults
        preferences.registrationLockOn = true
        preferences.numberVisibility = .myContacts
        let rows = PrivacyRowPresenter.sections(preferences: preferences, account: .unknown).flatMap(\.rows)
        XCTAssertEqual(rows.first { $0.kind == .registrationLock }?.valueText, "On")
        XCTAssertEqual(rows.first { $0.kind == .numberVisibility }?.valueText, "My contacts")
    }

    // MARK: MSGR-9.7-IOS: On · last backup <relative>

    private func secureBackupsValue(_ state: BackupState, verified: Date?, now: Date) -> String? {
        PrivacyRowPresenter.sections(
            preferences: .defaults,
            account: AccountSummary(username: nil, linkedDevices: nil, backupState: state),
            backupLastVerified: verified,
            now: now
        ).flatMap(\.rows).first { $0.kind == .secureBackups }?.valueText
    }

    func testAnOnBackupReadsItsServerVerifiedTimeRelativeToNow() {
        let now = Date(timeIntervalSince1970: 1_768_478_400)
        XCTAssertEqual(
            secureBackupsValue(.on, verified: now.addingTimeInterval(-2 * 3600 - 59), now: now),
            "On · last backup 2 hours ago"
        )
        XCTAssertEqual(secureBackupsValue(.on, verified: nil, now: now), "On", "no verified time read yet")
    }

    func testTheVerifiedTimeNeverChangesAnOffOrPendingRow() {
        let now = Date(timeIntervalSince1970: 1_768_478_400)
        XCTAssertEqual(secureBackupsValue(.off, verified: now, now: now), "Off")
        XCTAssertEqual(secureBackupsValue(.pendingFirstBackup, verified: now, now: now), "Pending first backup")
    }

    func testRelativeTimeBoundaries() {
        let now = Date(timeIntervalSince1970: 1_768_478_400)
        let ago = { (seconds: TimeInterval) in
            PrivacyRowPresenter.relativeTime(now.addingTimeInterval(-seconds), now: now)
        }
        XCTAssertEqual(ago(-30), "just now", "a time ahead of the clock")
        XCTAssertEqual(ago(59), "just now")
        XCTAssertEqual(ago(60), "1 minute ago")
        XCTAssertEqual(ago(59 * 60), "59 minutes ago")
        XCTAssertEqual(ago(3600), "1 hour ago")
        XCTAssertEqual(ago(23 * 3600 + 3599), "23 hours ago")
        XCTAssertEqual(ago(86400), "yesterday")
        XCTAssertEqual(ago(2 * 86400), "2 days ago")
    }
}
