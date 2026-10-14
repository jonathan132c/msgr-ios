import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// AC1 (MSGR-4.8-IOS), the half `swift test` can reach: the four section headers and twelve rows in the Privacy
/// artboard's order with its labels and identifiers; which rows are inert; the honest live values for rows owned by
/// later tickets.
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

    func testTwelveRowsInArtboardOrder() {
        let rows = sections.flatMap(\.rows)
        XCTAssertEqual(rows.map(\.label), [
            "Username",
            "Who can see my number",
            "Who can find me by number",
            "Read receipts",
            "Typing indicators",
            "Default timer for new chats",
            "App lock",
            "Block screenshots",
            "Always relay calls",
            "Registration lock PIN",
            "Linked devices",
            "Secure backups",
        ])
        let expectedIdentifiers = PrivacyRowKind.allCases.map { "privacy-row-\($0.rawValue)" }
        XCTAssertEqual(rows.map(\.accessibilityIdentifier), expectedIdentifiers)
        XCTAssertEqual(sections.map(\.rows.count), [3, 3, 3, 3])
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
        XCTAssertEqual(toggles, [.readReceipts, .typingIndicators, .appLock, .blockScreenshots, .relayCalls])
        XCTAssertEqual(rows.filter(\.showsChevron).map(\.kind), [.username, .defaultTimer, .secureBackups])
        XCTAssertEqual(
            rows.filter { !$0.isInteractive }.map(\.kind),
            [.defaultTimer, .linkedDevices, .secureBackups]
        )
        XCTAssertEqual(
            rows.first { $0.kind == .findByNumber }?.isInteractive,
            true,
            "Who can find me by number opens its chooser (MSGR-2.9-IOS)"
        )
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
        XCTAssertEqual(values[.defaultTimer], "Off")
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
    }

    func testRegistrationLockAndVisibilityReadThePreferences() {
        var preferences = PrivacyPreferences.defaults
        preferences.registrationLockOn = true
        preferences.numberVisibility = .myContacts
        let rows = PrivacyRowPresenter.sections(preferences: preferences, account: .unknown).flatMap(\.rows)
        XCTAssertEqual(rows.first { $0.kind == .registrationLock }?.valueText, "On")
        XCTAssertEqual(rows.first { $0.kind == .numberVisibility }?.valueText, "My contacts")
    }
}
