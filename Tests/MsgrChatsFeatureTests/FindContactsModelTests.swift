import Foundation
import MsgrChatsFeature
import XCTest

/// MSGR-2.9-IOS AC5: Find contacts prompts only on Continue, never claims a prompt when iOS will not ask again, reads
/// only what limited access shares, and opens the chosen contact's conversation.
@MainActor
final class FindContactsModelTests: XCTestCase {
    private static let mara = DiscoveredContact(aci: "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d", displayName: "Mara")
    private static let ada = DiscoveredContact(aci: "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d", displayName: "ada")

    private var settingsOpened = 0
    private var opened: [String] = []

    private func makeModel(_ discovery: FakeContactDiscovery) -> FindContactsModel {
        FindContactsModel(
            discovering: discovery,
            openSettings: { [unowned self] in settingsOpened += 1 },
            open: { [unowned self] aci in
                opened.append(aci)
                return "conversation-\(aci)"
            }
        )
    }

    func testNotDeterminedExplainsFirstAndPromptsOnlyOnContinue() async {
        let discovery = FakeContactDiscovery(.notDetermined, found: [Self.mara])
        let model = makeModel(discovery)
        await model.start()
        XCTAssertEqual(model.phase, .needsPermission)
        XCTAssertEqual(discovery.requests, 0)
        XCTAssertEqual(discovery.discoveries, 0, "nothing was looked up before the user agreed")

        await model.continueWithContacts()

        XCTAssertEqual(discovery.requests, 1)
        XCTAssertEqual(model.phase, .results([Self.mara]))
        XCTAssertEqual(model.choose(Self.mara), "conversation-\(Self.mara.aci)")
        XCTAssertEqual(opened, [Self.mara.aci])
    }

    func testDeniedOrRestrictedOffersSettingsWithNoPromptAndNoLookup() async {
        for access in [ContactsAccess.denied, .restricted] {
            let discovery = FakeContactDiscovery(access)
            let model = makeModel(discovery)
            await model.start()
            await model.continueWithContacts()
            XCTAssertEqual(model.phase, .blocked(access))
            XCTAssertTrue(model.offersSettings)
            XCTAssertEqual(discovery.requests, 0, "\(access) prompted")
            XCTAssertEqual(discovery.discoveries, 0, "\(access) looked numbers up")
            XCTAssertFalse(model.explanation.lowercased().contains("prompt"))
            XCTAssertTrue(model.explanation.contains("username"), "messaging stays usable")
        }
        let model = makeModel(FakeContactDiscovery(.denied))
        await model.start()
        model.openSettings()
        XCTAssertEqual(settingsOpened, 1)
    }

    func testLimitedAccessDiscoversOnlyTheSharedContactsAndSaysSo() async {
        let discovery = FakeContactDiscovery(.limited, found: [Self.mara, Self.ada])
        let model = makeModel(discovery)
        await model.start()
        XCTAssertTrue(model.isLimited)
        XCTAssertTrue(model.offersSettings, "limited access may share more in Settings")
        XCTAssertEqual(model.phase, .results([Self.ada, Self.mara]), "sorted by name")
        XCTAssertTrue(model.explanation.contains("shared"))
        XCTAssertEqual(discovery.requests, 0)
    }

    func testAuthorizedDiscoversAtOnceAndAFailureOffersARetry() async {
        let model = makeModel(FakeContactDiscovery(.authorized, failure: .rateLimited))
        await model.start()
        XCTAssertEqual(model.phase, .failed(.rateLimited))
        XCTAssertTrue(model.explanation.contains("later"))
    }
}
