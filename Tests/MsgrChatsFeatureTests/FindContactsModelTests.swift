import Foundation
@testable import MsgrChatsFeature
import XCTest

/// MSGR-2.9-IOS AC5: Find contacts prompts only on Continue, never claims a prompt when iOS will not ask again, reads
/// only what limited access shares, and opens the chosen contact's conversation.
@MainActor
final class FindContactsModelTests: XCTestCase {
    private static let mara = DiscoveredContact(
        aci: "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d",
        displayName: "Mara",
        contactName: "Mara"
    )
    private static let ada = DiscoveredContact(
        aci: "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d",
        displayName: "ada",
        contactName: "ada"
    )

    private var settingsOpened = 0
    private var opened: [String] = []
    private var openedNames: [String?] = []

    private func makeModel(_ discovery: FakeContactDiscovery) -> FindContactsModel {
        FindContactsModel(
            discovering: discovery,
            openSettings: { [unowned self] in settingsOpened += 1 },
            open: { [unowned self] aci, contactName in
                opened.append(aci)
                openedNames.append(contactName)
                return "conversation-\(aci)"
            }
        )
    }

    /// MSGR-2.12-IOS: choosing hands the store the contact's address-book name, and a nameless contact's picker
    /// placeholder is never handed on as a name.
    func testChoosingPassesTheContactNameButNeverThePlaceholder() async {
        let nameless = DiscoveredContact(
            aci: "2b3c4d5e-6f7a-4b8c-9d0e-1f2a3b4c5d6e",
            displayName: "Contact on msgr",
            contactName: nil
        )
        let model = makeModel(FakeContactDiscovery(.authorized, found: [Self.mara, nameless]))
        await model.start()

        XCTAssertEqual(model.choose(Self.mara), "conversation-\(Self.mara.aci)")
        XCTAssertEqual(model.choose(nameless), "conversation-\(nameless.aci)")

        XCTAssertEqual(opened, [Self.mara.aci, nameless.aci])
        XCTAssertEqual(openedNames, ["Mara", nil])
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

    func testVerificationWaitsForResultsAndRecoversFromAReadFailure() async {
        let discovery = FakeContactDiscovery(
            .authorized, found: [Self.mara, Self.ada], verified: [Self.mara.aci]
        )
        let model = makeModel(discovery)
        discovery.verificationReadError = { [weak model] read in
            if read == 1 {
                return .failed
            }
            XCTAssertNil(model?.isVerified(Self.mara), "a failed stream must clear its last snapshot before retry")
            return nil
        }

        await model.observeVerification()
        XCTAssertEqual(discovery.verificationSubscriptions, 0)
        await model.start()
        XCTAssertNil(model.isVerified(Self.mara))
        let recovered = expectation(description: "verification read retried and recovered")
        let observation = Task {
            await model.observeVerification()
            recovered.fulfill()
        }
        defer { observation.cancel() }
        await fulfillment(of: [recovered], timeout: 5)

        XCTAssertEqual(model.phase, .results([Self.ada, Self.mara]))
        XCTAssertEqual(discovery.verificationSubscriptions, 2)
        XCTAssertEqual(model.isVerified(Self.mara), true)
        XCTAssertEqual(model.isVerified(Self.ada), false)
        XCTAssertEqual(discovery.discoveries, 1)
        XCTAssertEqual(discovery.requests, 0)
    }

    func testAccountWideVerificationIsLimitedToDiscoveryCandidates() async throws {
        let discovery: any ContactDiscovering = FakeContactDiscovery(
            .authorized, verified: [Self.mara.aci, Self.ada.aci]
        )
        let updates = try await discovery.verifiedContactACIs(in: [Self.mara.aci])
        var iterator = updates.makeAsyncIterator()
        let peers = try await iterator.next()
        XCTAssertEqual(peers, [Self.mara.aci])
    }

    func testEmptyAndFailedDiscoveryNeverSubscribeToVerification() async {
        for discovery in [FakeContactDiscovery(.authorized), FakeContactDiscovery(.authorized, failure: .failed)] {
            let model = makeModel(discovery)
            await model.start()
            await model.observeVerification()
            XCTAssertEqual(discovery.verificationSubscriptions, 0)
        }
    }
}
